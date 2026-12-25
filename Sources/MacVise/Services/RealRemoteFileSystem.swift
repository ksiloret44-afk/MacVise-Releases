import Foundation

public struct ServerTelemetry: Equatable, Sendable {
    public let hostname: String
    public let cpuLoad: String
    public let ramText: String
    public let ramPercent: Double
    public let diskText: String
    public let diskPercent: Double
    public let uptime: String
}

@MainActor
public class RealRemoteFileSystem: ObservableObject, RemoteFileSystemProtocol {
    @Published public var isConnected: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var currentPath: String = "/"
    @Published public var homePath: String = "/"
    @Published public var items: [FileItem] = []
    @Published public var showHiddenFiles: Bool = false
    @Published public var errorMessage: String? = nil

    @Published public private(set) var backHistory: [String] = []
    @Published public private(set) var forwardHistory: [String] = []

    public var canGoBack: Bool { !backHistory.isEmpty }
    public var canGoForward: Bool { !forwardHistory.isEmpty }

    public var onLog: ((String) -> Void)?

    private var profile: SSHProfile?
    private var password: String?
    public var otpCode: String? = nil

    public var activeProfile: SSHProfile? { profile }
    public var activePassword: String? { password }
    public var activeControlSocketPath: String? { controlSocketPath }

    // Socket ControlMaster SSH multiplexé (rend chaque navigation SFTP instantanée ~30ms !)
    private var controlSocketPath: String?
    private var masterProcess: Process?
    private var masterStdinPipe: Pipe?
    /// Activé automatiquement sur les serveurs SFTP-only (ex: OVH mutualisé) où le shell SSH est restreint
    private var useNativeSFTPSubsystem: Bool = false

    private static let beginMarker = "===MV_BEGIN==="
    private static let endMarker = "===MV_END==="
    private static let beginEcho = "printf '%s\\n' '===MV''_BEGIN==='"
    private static let endEcho = "printf '%s\\n' '===MV''_END==='"

    public init() {}

    public func connect(profile: SSHProfile, password: String?) async throws {
        stopControlMaster()
        if let validationError = SSHSecurityValidator.validateProfile(profile) {
            self.errorMessage = validationError
            onLog?("[Sécurité SSH] \(validationError)")
            throw NSError(domain: "SSHSecurityError", code: 400, userInfo: [NSLocalizedDescriptionKey: validationError])
        }
        self.profile = profile
        self.password = password
        self.useNativeSFTPSubsystem = false
        self.backHistory.removeAll()
        self.forwardHistory.removeAll()

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)

        // Mode FTP / FTPS (TLS) via /usr/bin/curl sécurisé (--config - sur stdin, zéro fuite ps aux)
        if profile.isFTP {
            let protoLabel = profile.effectiveProtocol == .ftps ? "FTPS (TLS)" : "FTP"
            onLog?("[\(protoLabel)] Connexion à \(cleanUser)@\(cleanHost):\(profile.port)...")
            let testURL = ftpURL(for: "/", isDirectory: true)
            let (_, code, err) = await runFTPCurl(extraArgs: ["--list-only"], url: testURL)
            if code != 0 {
                let errorMsg = err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Échec de connexion \(protoLabel) (code: \(code))"
                    : err.trimmingCharacters(in: .whitespacesAndNewlines)
                self.errorMessage = errorMsg
                onLog?("[Erreur \(protoLabel)] \(errorMsg)")
                throw NSError(domain: "FTPError", code: Int(code), userInfo: [NSLocalizedDescriptionKey: errorMsg])
            }
            self.homePath = "/"
            let reqInit = profile.initialRemoteDir.trimmingCharacters(in: .whitespacesAndNewlines)
            self.currentPath = (!reqInit.isEmpty && reqInit.hasPrefix("/")) ? reqInit : "/"
            self.isConnected = true
            self.errorMessage = nil
            onLog?("[\(protoLabel)] Connecté ! Dossier initial : \(self.currentPath)")
            await refresh()
            // Si le dossier initial (ex: ancien chemin SSH /homez...) n'est pas accessible en FTP chrooté, retomber sur /
            if self.errorMessage != nil && self.currentPath != "/" {
                onLog?("[\(protoLabel)] Retour automatique à la racine /")
                self.currentPath = "/"
                await refresh()
            }
            return
        }

        onLog?("[SSH] Connexion à \(cleanUser)@\(cleanHost):\(profile.port)...")

        // 1. Démarrer un canal SSH ControlMaster multiplexé en arrière-plan
        let masterReady = await startControlMaster(profile: profile, password: password)
        if masterReady {
            onLog?("[SSH] Tunnel multiplexé actif (mode haute vitesse SFTP)")
        }

        // 2. Test de connexion et récupération du dossier initial (avec bascule auto SFTP natif si serveur SFTP-only type OVH)
        let (cleanOut, exitCode, err) = await runWrappedSSHCommand("pwd")
        var detectedHome = cleanOut
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix("/") })

        if exitCode != 0 || detectedHome == nil {
            // Tester le sous-système SFTP natif (/usr/bin/sftp) — indispensable pour OVH mutualisé & serveurs SFTP-only !
            let (sftpPwdOut, sftpCode, sftpErr) = await runSFTPBatch("pwd\n")
            if sftpCode == 0 {
                self.useNativeSFTPSubsystem = true
                onLog?("[SFTP] Serveur SFTP-only détecté (mode sous-système SFTP natif activé)")
                // "Remote working directory: /homez.956/rpphonv"
                if let line = sftpPwdOut.components(separatedBy: .newlines).first(where: { $0.contains("/") }),
                   let slashIdx = line.firstIndex(of: "/") {
                    detectedHome = String(line[slashIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    detectedHome = "/"
                }
            } else {
                stopControlMaster()
                let combined = (!err.isEmpty ? err : (!sftpErr.isEmpty ? sftpErr : cleanOut)).trimmingCharacters(in: .whitespacesAndNewlines)
                let errorMsg = combined.isEmpty ? "Échec de connexion SSH/SFTP (code: \(exitCode))" : combined
                self.errorMessage = errorMsg
                onLog?("[Erreur SSH] \(errorMsg)")
                throw NSError(domain: "SFTPError", code: Int(exitCode), userInfo: [NSLocalizedDescriptionKey: errorMsg])
            }
        }

        let finalHome = detectedHome ?? "/"
        self.homePath = finalHome

        let requestedInitial = profile.initialRemoteDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedInitial.isEmpty && requestedInitial != "/" {
            self.currentPath = requestedInitial
        } else {
            self.currentPath = finalHome
        }

        self.isConnected = true
        self.errorMessage = nil
        onLog?("[SSH] Connecté ! Dossier initial : \(self.currentPath)")
        await refresh()
    }

    public func disconnect() async {
        onLog?("[SSH] Déconnecté.")
        stopControlMaster()
        self.password = nil
        self.otpCode = nil
        self.isConnected = false
        self.isLoading = false
        self.items = []
        self.backHistory.removeAll()
        self.forwardHistory.removeAll()
        self.errorMessage = nil
    }

    public func navigateTo(path: String) async {
        await navigateTo(path: path, recordHistory: true)
    }

    public func navigateTo(path: String, recordHistory: Bool) async {
        guard isConnected else { return }
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if recordHistory && !currentPath.isEmpty && currentPath != clean {
            backHistory.append(currentPath)
            forwardHistory.removeAll()
        }
        self.currentPath = clean
        await refresh()
    }

    public func goBack() async {
        guard let prev = backHistory.popLast() else { return }
        forwardHistory.append(currentPath)
        await navigateTo(path: prev, recordHistory: false)
    }

    public func goForward() async {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(currentPath)
        await navigateTo(path: next, recordHistory: false)
    }

    public func navigateHome() async {
        await navigateTo(path: homePath.isEmpty ? "/" : homePath)
    }

    public func navigateUp() async {
        guard isConnected else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        let target = parent.isEmpty ? "/" : parent
        await navigateTo(path: target)
    }

    public func refresh() async {
        guard isConnected else { return }
        isLoading = true
        defer { isLoading = false }

        let output: String
        let exitCode: Int32
        let err: String

        if profile?.isFTP == true {
            let url = ftpURL(for: currentPath, isDirectory: true)
            (output, exitCode, err) = await runFTPCurl(extraArgs: [], url: url)
        } else if useNativeSFTPSubsystem {
            let qPath = sftpDoubleQuote(currentPath)
            (output, exitCode, err) = await runSFTPBatch("cd \(qPath)\nls -la\n")
        } else {
            let escapedPath = shellSingleQuote(currentPath)
            let cmd = "cd \(escapedPath) && LC_ALL=C command ls -la"
            let res = await runWrappedSSHCommand(cmd)
            // Si le shell SSH a répondu 0 mais sans aucune entrée ls (ex: bannière OVH SFTP-only), basculer automatiquement sur /usr/bin/sftp !
            let hasLsLine = res.stdout.components(separatedBy: .newlines).contains { l in
                let t = l.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("d") || t.hasPrefix("-") || t.hasPrefix("l")
            }
            if !hasLsLine {
                let qPath = sftpDoubleQuote(currentPath)
                let sftpRes = await runSFTPBatch("cd \(qPath)\nls -la\n")
                if sftpRes.exitCode == 0 {
                    self.useNativeSFTPSubsystem = true
                    onLog?("[SFTP] Bascule automatique sur le sous-système SFTP natif")
                    (output, exitCode, err) = sftpRes
                } else {
                    (output, exitCode, err) = res
                }
            } else {
                (output, exitCode, err) = res
            }
        }
        if exitCode != 0 {
            let msg = err.isEmpty ? "Impossible de lire le dossier \(currentPath)" : err
            self.errorMessage = msg
            onLog?("[Transfert] Erreur lecture \(currentPath) : \(msg)")
            return
        }

        var parsedItems: [FileItem] = []
        let lines = output.components(separatedBy: .newlines)
        for rawLine in lines {
            let cleanLine = rawLine.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
            if cleanLine.isEmpty || cleanLine.hasPrefix("total ") { continue }

            guard let item = parseLsLine(cleanLine, parentPath: currentPath) else { continue }
            parsedItems.append(item)
        }

        self.items = parsedItems.filter { showHiddenFiles ? true : !$0.isHidden }.sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory && !$1.isDirectory
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        self.errorMessage = nil
    }

    public func createDirectory(named name: String) async -> Bool {
        guard isConnected else { return false }
        let newPath = joinRemotePath(currentPath, name)
        if profile?.isFTP == true {
            let (_, code, err) = await runFTPCurl(extraArgs: ["-Q", "MKD \(newPath)"], url: ftpURL(for: "/", isDirectory: true))
            if code == 0 {
                onLog?("[FTP] Dossier créé : \(newPath)")
                await refresh()
                return true
            }
            onLog?("[FTP] Erreur MKD : \(err)")
            return false
        }
        if useNativeSFTPSubsystem {
            let (_, code, err) = await runSFTPBatch("mkdir \(sftpDoubleQuote(newPath))\n")
            if code == 0 {
                onLog?("[SFTP] Dossier créé : \(newPath)")
                await refresh()
                return true
            }
            onLog?("[SFTP] Erreur mkdir : \(err)")
            return false
        }
        let cmd = "mkdir -p \(shellSingleQuote(newPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Dossier créé : \(newPath)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur mkdir : \(err)")
        return false
    }

    public func createEmptyFile(named name: String) async -> Bool {
        guard isConnected else { return false }
        let newPath = joinRemotePath(currentPath, name)
        let cmd = "touch \(shellSingleQuote(newPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Fichier créé : \(newPath)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur touch : \(err)")
        return false
    }

    public func delete(item: FileItem) async -> Bool {
        return await deleteMultiple(items: [item])
    }

    private func deleteFTPItemRecursively(path: String, isDirectory: Bool, depth: Int = 0) async -> Bool {
        if !isDirectory {
            let (_, code, err) = await runFTPCurl(extraArgs: ["-Q", "DELE \(path)"], url: ftpURL(for: "/", isDirectory: true))
            if code != 0 {
                onLog?("[FTP] Erreur suppression \(path) : \(err)")
                return false
            }
            return true
        }
        // Chemin rapide si le dossier est déjà vide
        let (_, fastCode, _) = await runFTPCurl(extraArgs: ["-Q", "RMD \(path)"], url: ftpURL(for: "/", isDirectory: true))
        if fastCode == 0 { return true }
        guard depth < 20 else { return false }

        let (listOut, listCode, _) = await runFTPCurl(extraArgs: [], url: ftpURL(for: path, isDirectory: true))
        if listCode == 0 {
            for rawLine in listOut.components(separatedBy: .newlines) {
                let clean = rawLine.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
                if clean.isEmpty || clean.hasPrefix("total ") { continue }
                guard let child = parseLsLine(clean, parentPath: path) else { continue }
                if child.name == "." || child.name == ".." { continue }
                _ = await deleteFTPItemRecursively(path: child.path, isDirectory: child.isDirectory, depth: depth + 1)
            }
        }
        let (_, rmdCode, rmdErr) = await runFTPCurl(extraArgs: ["-Q", "RMD \(path)"], url: ftpURL(for: "/", isDirectory: true))
        if rmdCode != 0 {
            onLog?("[FTP] Erreur suppression dossier \(path) : \(rmdErr)")
            return false
        }
        return true
    }

    private func collectSFTPDeleteCommands(path: String, isDirectory: Bool, depth: Int = 0) async -> String {
        if !isDirectory {
            return "rm \(sftpDoubleQuote(path))\n"
        }
        var cmds = ""
        if depth < 20 {
            let (listOut, listCode, _) = await runSFTPBatch("cd \(sftpDoubleQuote(path))\nls -la\n")
            if listCode == 0 {
                for rawLine in listOut.components(separatedBy: .newlines) {
                    let clean = rawLine.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
                    if clean.isEmpty || clean.hasPrefix("total ") { continue }
                    guard let child = parseLsLine(clean, parentPath: path) else { continue }
                    if child.name == "." || child.name == ".." { continue }
                    cmds += await collectSFTPDeleteCommands(path: child.path, isDirectory: child.isDirectory, depth: depth + 1)
                }
            }
        }
        cmds += "rmdir \(sftpDoubleQuote(path))\n"
        return cmds
    }

    public func deleteMultiple(items targetItems: [FileItem]) async -> Bool {
        guard isConnected, !targetItems.isEmpty else { return false }
        if profile?.isFTP == true {
            var allOK = true
            for it in targetItems {
                let ok = await deleteFTPItemRecursively(path: it.path, isDirectory: it.isDirectory)
                if !ok { allOK = false }
            }
            if allOK { onLog?("[FTP] Supprimé (\(targetItems.count) élément(s))") }
            await refresh()
            return allOK
        }
        if useNativeSFTPSubsystem {
            var cmds = ""
            for it in targetItems {
                cmds += await collectSFTPDeleteCommands(path: it.path, isDirectory: it.isDirectory)
            }
            let (_, code, err) = await runSFTPBatch(cmds)
            if code == 0 {
                onLog?("[SFTP] Supprimé (\(targetItems.count) élément(s))")
                await refresh()
                return true
            }
            onLog?("[SFTP] Erreur suppression : \(err)")
            await refresh()
            return false
        }
        let quotedPaths = targetItems.map { shellSingleQuote($0.path) }.joined(separator: " ")
        let cmd = "rm -rf \(quotedPaths)"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Supprimé (\(targetItems.count) élément(s))")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur rm : \(err)")
        return false
    }

    public func rename(item: FileItem, to newName: String) async -> Bool {
        guard isConnected else { return false }
        let parent = (item.path as NSString).deletingLastPathComponent
        let newPath = joinRemotePath(parent.isEmpty ? "/" : parent, newName)
        if profile?.isFTP == true {
            let (_, code, err) = await runFTPCurl(
                extraArgs: ["-Q", "RNFR \(item.path)", "-Q", "RNTO \(newPath)"],
                url: ftpURL(for: "/", isDirectory: true)
            )
            if code == 0 {
                onLog?("[FTP] Renommé : \(item.name) -> \(newName)")
                await refresh()
                return true
            }
            onLog?("[FTP] Erreur renommage : \(err)")
            return false
        }
        if useNativeSFTPSubsystem {
            let (_, code, err) = await runSFTPBatch("rename \(sftpDoubleQuote(item.path)) \(sftpDoubleQuote(newPath))\n")
            if code == 0 {
                onLog?("[SFTP] Renommé : \(item.name) -> \(newName)")
                await refresh()
                return true
            }
            onLog?("[SFTP] Erreur renommage : \(err)")
            return false
        }
        let cmd = "mv \(shellSingleQuote(item.path)) \(shellSingleQuote(newPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Renommé : \(item.name) -> \(newName)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur mv : \(err)")
        return false
    }

    public func changePermissions(item: FileItem, permissions: String) async -> Bool {
        return await changePermissions(item: item, permissions: permissions, recursive: false)
    }

    public func changePermissions(item: FileItem, permissions: String, recursive: Bool) async -> Bool {
        guard isConnected else { return false }
        let recFlag = (recursive && item.isDirectory) ? "-R " : ""
        let cmd = "chmod \(recFlag)\(permissions) \(shellSingleQuote(item.path))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Chmod \(recFlag)\(permissions) sur \(item.path)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur chmod : \(err)")
        return false
    }

    public func calculateSize(item: FileItem) async -> String {
        guard isConnected else { return "--" }
        let cmd = "du -sh \(shellSingleQuote(item.path)) 2>/dev/null | cut -f1"
        let (out, exitCode, _) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            let clean = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "--" : clean
        }
        return "--"
    }

    public func paste(item: FileItem, isCut: Bool) async -> Bool {
        guard isConnected else { return false }
        let destPath = joinRemotePath(currentPath, item.name)
        let cmd = isCut
            ? "mv \(shellSingleQuote(item.path)) \(shellSingleQuote(destPath))"
            : "cp -r \(shellSingleQuote(item.path)) \(shellSingleQuote(destPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] \(isCut ? "Déplacé" : "Copié") : \(item.path) -> \(destPath)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur \(isCut ? "mv" : "cp") : \(err)")
        return false
    }

    public func remoteFileExists(path: String) async -> Bool {
        guard isConnected else { return false }
        let cmd = "test -e \(shellSingleQuote(path))"
        let (_, exitCode, _) = await runWrappedSSHCommand(cmd)
        return exitCode == 0
    }

    public func createSymlink(target: String, linkName: String) async -> Bool {
        guard isConnected else { return false }
        let linkPath = joinRemotePath(currentPath, linkName)
        let cmd = "ln -s \(shellSingleQuote(target)) \(shellSingleQuote(linkPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Lien symbolique créé : \(linkPath) -> \(target)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur ln -s : \(err)")
        return false
    }

    public func duplicate(item: FileItem) async -> Bool {
        guard isConnected else { return false }
        let parent = (item.path as NSString).deletingLastPathComponent
        let baseParent = parent.isEmpty ? "/" : parent
        let ext = (item.name as NSString).pathExtension
        let baseName = (item.name as NSString).deletingPathExtension
        let copyName = ext.isEmpty ? "\(item.name)_copie" : "\(baseName)_copie.\(ext)"
        let destPath = joinRemotePath(baseParent, copyName)
        let cmd = "cp -r \(shellSingleQuote(item.path)) \(shellSingleQuote(destPath))"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SFTP] Dupliqué : \(item.name) -> \(copyName)")
            await refresh()
            return true
        }
        onLog?("[SFTP] Erreur duplication : \(err)")
        return false
    }

    public func installPublicKey(_ publicKey: String) async -> Bool {
        guard isConnected else { return false }
        let cleanKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return false }
        let cmd = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && (grep -qxF \(shellSingleQuote(cleanKey)) ~/.ssh/authorized_keys 2>/dev/null || printf '\\n%s\\n' \(shellSingleQuote(cleanKey)) >> ~/.ssh/authorized_keys)"
        let (_, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            onLog?("[SSH] Clé publique installée dans ~/.ssh/authorized_keys !")
            return true
        }
        onLog?("[SSH] Erreur installation clé : \(err)")
        return false
    }

    public func executeCommand(_ remoteCommand: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        let escapedPath = shellSingleQuote(currentPath)
        let fullCmd = "cd \(escapedPath) 2>/dev/null; \(remoteCommand)"
        return await runWrappedSSHCommand(fullCmd)
    }

    /// Transfert réel Upload (Local -> Serveur) ou Download (Serveur -> Local) via SCP avec suivi en direct + annulation
    public func transferFile(
        sourcePath: String,
        destinationPath: String,
        direction: TransferDirection,
        isDirectory: Bool,
        onProcessCreated: ((Process) -> Void)? = nil,
        onProgressBytes: ((Int64) -> Void)? = nil
    ) async -> (success: Bool, error: String?) {
        guard let p = profile else { return (false, "Non connecté") }

        if p.isFTP {
            return await transferViaFTP(
                sourcePath: sourcePath,
                destinationPath: destinationPath,
                direction: direction,
                isDirectory: isDirectory,
                onProgressBytes: onProgressBytes
            )
        }

        if useNativeSFTPSubsystem {
            let rec = isDirectory ? "-r " : ""
            let cmd = direction == .upload
                ? "put \(rec)\(sftpDoubleQuote(sourcePath)) \(sftpDoubleQuote(destinationPath))\n"
                : "get \(rec)\(sftpDoubleQuote(sourcePath)) \(sftpDoubleQuote(destinationPath))\n"
            let (_, code, err) = await runSFTPBatch(cmd)
            if code == 0 {
                if direction == .upload, let sz = (try? FileManager.default.attributesOfItem(atPath: sourcePath)[.size] as? Int64) {
                    onProgressBytes?(sz)
                } else if direction == .download, let sz = (try? FileManager.default.attributesOfItem(atPath: destinationPath)[.size] as? Int64) {
                    onProgressBytes?(sz)
                }
                return (true, nil)
            }
            return (false, err.isEmpty ? "Erreur transfert SFTP (code \(code))" : err)
        }

        let cleanHost = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentPwd = self.password ?? ""
        let port = p.port
        let authMethod = p.authMethod
        let keyPath = p.keyPath
        let activeSocket = activeControlSocket()

        onLog?("[SCP] \(direction == .upload ? "Upload" : "Download") : \((sourcePath as NSString).lastPathComponent)")

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                var tmpExpectPath: String? = nil

                if let sock = activeSocket {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/scp")
                    var args: [String] = []
                    if isDirectory { args.append("-r") }
                    args.append(contentsOf: [
                        "-P", "\(port)",
                        "-o", "ControlPath=\(sock)",
                        "-o", "ControlMaster=no",
                        "-o", "StrictHostKeyChecking=yes",
                        "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
                        "-o", "BatchMode=yes"
                    ])
                    if direction == .upload {
                        args.append(sourcePath)
                        args.append("\(cleanUser)@\(cleanHost):\(destinationPath)")
                    } else {
                        args.append("\(cleanUser)@\(cleanHost):\(sourcePath)")
                        args.append(destinationPath)
                    }
                    process.arguments = args
                } else if authMethod == .password && !currentPwd.isEmpty {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/expect")
                    let recFlag = isDirectory ? "-r " : ""

                    let srcArg: String
                    let dstArg: String
                    if direction == .upload {
                        srcArg = Self.escapeForTclBraces(sourcePath)
                        dstArg = Self.escapeForTclBraces("\(cleanUser)@\(cleanHost):\(destinationPath)")
                    } else {
                        srcArg = Self.escapeForTclBraces("\(cleanUser)@\(cleanHost):\(sourcePath)")
                        dstArg = Self.escapeForTclBraces(destinationPath)
                    }

                    let tmpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("macvise_scp_\(UUID().uuidString).exp")
                    tmpExpectPath = tmpPath

                    let script = """
                    set timeout 600
                    set mv_pass $env(MACVISE_SSH_PASS)
                    spawn -noecho /usr/bin/scp \(recFlag)-P \(port) -o StrictHostKeyChecking=yes -o UserKnownHostsFile={\(HostKeyManager.openSSHKnownHostsPath)} -o PreferredAuthentications=password,keyboard-interactive -- \(srcArg) \(dstArg)
                    expect {
                        -re "(?i)(password|passphrase).*:" {
                            send -- "$mv_pass\\r"
                            exp_continue
                        }
                        "yes/no" {
                            send "yes\\r"
                            exp_continue
                        }
                        timeout {
                            send_error "Timeout SCP"
                            exit 255
                        }
                        eof
                    }
                    catch wait result
                    exit [lindex $result 3]
                    """
                    try? script.write(toFile: tmpPath, atomically: true, encoding: .utf8)
                    SSHSecurityValidator.restrictPermissions(path: tmpPath, isDirectory: false)
                    var env = ProcessInfo.processInfo.environment
                    env["MACVISE_SSH_PASS"] = currentPwd
                    process.environment = env
                    process.arguments = [tmpPath]
                } else {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/scp")
                    var args: [String] = []
                    if isDirectory { args.append("-r") }
                    args.append(contentsOf: [
                        "-P", "\(port)",
                        "-o", "StrictHostKeyChecking=yes",
                        "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
                        "-o", "BatchMode=yes"
                    ])
                    if authMethod == .publicKey {
                        let expandedKey = NSString(string: keyPath).expandingTildeInPath
                        args.append(contentsOf: ["-i", expandedKey])
                    }
                    if direction == .upload {
                        args.append(sourcePath)
                        args.append("\(cleanUser)@\(cleanHost):\(destinationPath)")
                    } else {
                        args.append("\(cleanUser)@\(cleanHost):\(sourcePath)")
                        args.append(destinationPath)
                    }
                    process.arguments = args
                }

                // Timer léger de suivi d'octets en temps réel pour les téléchargements
                var monitorTimer: DispatchSourceTimer? = nil
                if let progressCb = onProgressBytes, direction == .download, !isDirectory {
                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    timer.schedule(deadline: .now() + 0.25, repeating: 0.3)
                    timer.setEventHandler {
                        if let attrs = try? FileManager.default.attributesOfItem(atPath: destinationPath),
                           let sz = (attrs[.size] as? NSNumber)?.int64Value {
                            progressCb(sz)
                        }
                    }
                    timer.resume()
                    monitorTimer = timer
                }

                do {
                    try process.run()
                    onProcessCreated?(process)
                    process.waitUntilExit()
                    monitorTimer?.cancel()
                    if let tmp = tmpExpectPath {
                        try? FileManager.default.removeItem(atPath: tmp)
                    }
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let stdout = String(data: outData, encoding: .utf8) ?? ""
                    let stderr = String(data: errData, encoding: .utf8) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: (true, nil))
                    } else {
                        let msg = !stderr.isEmpty ? stderr : stdout
                        continuation.resume(returning: (false, msg.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                } catch {
                    monitorTimer?.cancel()
                    if let tmp = tmpExpectPath {
                        try? FileManager.default.removeItem(atPath: tmp)
                    }
                    continuation.resume(returning: (false, error.localizedDescription))
                }
            }
        }
    }

    // MARK: - SSH ControlMaster Multiplexing (navigation SFTP quasi instantanée)

    private func activeControlSocket() -> String? {
        guard let sock = controlSocketPath,
              let proc = masterProcess, proc.isRunning,
              FileManager.default.fileExists(atPath: sock) else {
            return nil
        }
        return sock
    }

    /// Auto-reconnexion transparente du tunnel ControlMaster après veille Mac ou coupure Wi-Fi
    public func ensureConnectionAlive() async {
        guard isConnected, let p = profile, p.autoReconnect else { return }
        if activeControlSocket() == nil {
            onLog?("[Auto-Reconnect] Reconnexion du tunnel SSH multiplexé...")
            _ = await startControlMaster(profile: p, password: password)
        }
    }

    private func startControlMaster(profile: SSHProfile, password: String?) async -> Bool {
        let shortId = String(UUID().uuidString.prefix(8))
        let sockDir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mv_sock")
        try? FileManager.default.createDirectory(atPath: sockDir, withIntermediateDirectories: true)
        SSHSecurityValidator.restrictPermissions(path: sockDir, isDirectory: true)
        let sockPath = (sockDir as NSString).appendingPathComponent("mv_\(shortId).sock")
        try? FileManager.default.removeItem(atPath: sockPath)

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanJump = profile.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyPath = NSString(string: profile.keyPath).expandingTildeInPath

        var sshArgs = [
            "-M",
            "-N",
            "-S", sockPath,
            "-p", "\(profile.port)",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
            "-o", "VerifyHostKeyDNS=no",
            "-o", "LogLevel=ERROR",
            "-o", "ServerAliveInterval=25",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=15"
        ]
        if !cleanJump.isEmpty {
            sshArgs.append(contentsOf: ["-J", cleanJump])
        }
        if profile.enableAgentForwarding {
            sshArgs.append("-A")
        }
        let hasSecret = !(password ?? "").isEmpty
        if profile.authMethod == .publicKey {
            sshArgs.append(contentsOf: ["-i", keyPath])
            if !hasSecret {
                sshArgs.append(contentsOf: ["-o", "BatchMode=yes"])
            }
        } else if profile.authMethod == .password {
            sshArgs.append(contentsOf: ["-o", "PreferredAuthentications=password,keyboard-interactive"])
        } else if profile.authMethod == .keyboardInteractive {
            sshArgs.append(contentsOf: ["-o", "PreferredAuthentications=keyboard-interactive,password"])
        }
        sshArgs.append("\(cleanUser)@\(cleanHost)")

        let masterBridge = """
        import os, sys, pty, select, signal

        pwd = os.environ.pop("MACVISE_SSH_PASS", "")
        otp = os.environ.pop("MACVISE_SSH_OTP", "")
        ssh_args = sys.argv[1:]

        pid, fd = pty.fork()
        if pid == 0:
            os.execv("/usr/bin/ssh", ["/usr/bin/ssh"] + ssh_args)
            os._exit(127)

        pwd_sent = False
        otp_sent = False
        yes_sent = False
        buf = b""
        stdin_fd = sys.stdin.fileno()

        try:
            while True:
                rlist, _, _ = select.select([stdin_fd, fd], [], [], 0.25)
                if fd in rlist:
                    try:
                        data = os.read(fd, 4096)
                    except OSError:
                        break
                    if not data:
                        break
                    if (not pwd_sent and pwd) or (not otp_sent and otp):
                        buf = (buf + data)[-512:]
                        low = buf.lower()
                        if (not yes_sent) and (b"yes/no" in low):
                            os.write(fd, b"yes\\r")
                            yes_sent = True
                            buf = b""
                        elif (not otp_sent) and otp and (b"verification code" in low or b"one-time" in low or b"otp" in low or b"passcode" in low or b"authenticator" in low):
                            os.write(fd, (otp + "\\r").encode("utf-8"))
                            otp_sent = True
                            buf = b""
                        elif (not pwd_sent) and pwd and ((b"password:" in low) or (b"passphrase" in low and b":" in low)):
                            os.write(fd, (pwd + "\\r").encode("utf-8"))
                            pwd_sent = True
                            buf = b""
                if stdin_fd in rlist:
                    try:
                        inp = os.read(stdin_fd, 256)
                    except OSError:
                        break
                    if not inp:
                        break
        finally:
            try: os.kill(pid, signal.SIGTERM)
            except Exception: pass
            try: os.close(fd)
            except Exception: pass
        """

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", masterBridge] + sshArgs

        var env = ProcessInfo.processInfo.environment
        if let pwd = password, !pwd.isEmpty {
            env["MACVISE_SSH_PASS"] = pwd
        }
        if let otp = otpCode, !otp.isEmpty {
            env["MACVISE_SSH_OTP"] = otp
        }
        proc.environment = env

        let inPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()

        do {
            try proc.run()
            self.masterProcess = proc
            self.masterStdinPipe = inPipe
            self.controlSocketPath = sockPath

            // Attendre jusqu'à 5s que la socket ControlMaster soit créée
            for _ in 0..<50 {
                if !proc.isRunning {
                    stopControlMaster()
                    return false
                }
                if FileManager.default.fileExists(atPath: sockPath) {
                    return true
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return FileManager.default.fileExists(atPath: sockPath)
        } catch {
            return false
        }
    }

    private func stopControlMaster() {
        let sock = controlSocketPath
        try? masterStdinPipe?.fileHandleForWriting.close()
        if let proc = masterProcess, proc.isRunning {
            proc.terminate()
        }
        masterProcess = nil
        masterStdinPipe = nil
        controlSocketPath = nil
        if let s = sock {
            try? FileManager.default.removeItem(atPath: s)
        }
    }

    // MARK: - Helpers SSH internes

    private func runWrappedSSHCommand(_ remoteCommand: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        if isConnected {
            await ensureConnectionAlive()
        }
        let wrapped = "\(Self.beginEcho); \(remoteCommand); _mv_rc=$?; \(Self.endEcho); exit $_mv_rc"
        let (rawOut, exitCode, rawErr) = await runSSHCommand(wrapped)

        if let startRange = rawOut.range(of: Self.beginMarker) {
            let afterStart = rawOut[startRange.upperBound...]
            if let endRange = afterStart.range(of: Self.endMarker) {
                var extracted = String(afterStart[..<endRange.lowerBound])
                extracted = extracted.replacingOccurrences(of: "\r\n", with: "\n")
                if extracted.hasPrefix("\n") { extracted.removeFirst() }
                if extracted.hasSuffix("\n") { extracted.removeLast() }
                return (extracted, exitCode, rawErr)
            }
        }

        let cleanedFallback = rawOut
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                return !trimmed.hasPrefix("spawn ")
                    && !trimmed.hasPrefix("Warning: Permanently added")
                    && !trimmed.contains("'s password:")
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (cleanedFallback, exitCode, rawErr)
    }

    private func runSSHCommand(_ remoteCommand: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        guard let p = profile else { return ("", 1, "Pas de profil configuré") }

        let cleanHost = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentPwd = self.password ?? ""
        let port = p.port
        let authMethod = p.authMethod
        let keyPath = p.keyPath
        let activeSocket = activeControlSocket()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                var tmpExpectPath: String? = nil

                if let sock = activeSocket {
                    // Ultra-rapide via le socket ControlMaster (~25ms !)
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                    process.arguments = [
                        "-p", "\(port)",
                        "-o", "ControlPath=\(sock)",
                        "-o", "ControlMaster=no",
                        "-o", "StrictHostKeyChecking=yes",
                        "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
                        "-o", "LogLevel=ERROR",
                        "-o", "BatchMode=yes",
                        "\(cleanUser)@\(cleanHost)",
                        remoteCommand
                    ]
                } else if authMethod == .password && !currentPwd.isEmpty {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/expect")
                    let tclCmdArg = Self.escapeForTclBraces(remoteCommand)

                    let tmpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("macvise_exp_\(UUID().uuidString).exp")
                    tmpExpectPath = tmpPath

                    let script = """
                    set timeout 25
                    set mv_pass $env(MACVISE_SSH_PASS)
                    log_user 1
                    spawn -noecho /usr/bin/ssh -p \(port) -o StrictHostKeyChecking=yes -o UserKnownHostsFile={\(HostKeyManager.openSSHKnownHostsPath)} -o LogLevel=ERROR -o PreferredAuthentications=password,keyboard-interactive -- \(cleanUser)@\(cleanHost) \(tclCmdArg)
                    expect {
                        -re "(?i)(password|passphrase).*:" {
                            send -- "$mv_pass\\r"
                            exp_continue
                        }
                        "yes/no" {
                            send "yes\\r"
                            exp_continue
                        }
                        timeout {
                            send_error "Timeout: Le serveur SSH n'a pas répondu à temps."
                            exit 255
                        }
                        eof
                    }
                    catch wait result
                    exit [lindex $result 3]
                    """
                    try? script.write(toFile: tmpPath, atomically: true, encoding: .utf8)
                    SSHSecurityValidator.restrictPermissions(path: tmpPath, isDirectory: false)
                    var env = ProcessInfo.processInfo.environment
                    env["MACVISE_SSH_PASS"] = currentPwd
                    process.environment = env
                    process.arguments = [tmpPath]
                } else {
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                    var args = [
                        "-p", "\(port)",
                        "-o", "StrictHostKeyChecking=yes",
                        "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
                        "-o", "LogLevel=ERROR",
                        "-o", "ConnectTimeout=15",
                        "-o", "BatchMode=yes"
                    ]
                    if authMethod == .publicKey {
                        let expandedKey = NSString(string: keyPath).expandingTildeInPath
                        args.append(contentsOf: ["-i", expandedKey])
                    }
                    args.append("\(cleanUser)@\(cleanHost)")
                    args.append(remoteCommand)
                    process.arguments = args
                }

                do {
                    try process.run()

                    // Lecture parallèle de stdout et stderr AVANT waitUntilExit() pour éviter le deadlock Unix (>64 Ko sur gros dossiers !)
                    var outData = Data()
                    var errData = Data()
                    let readGroup = DispatchGroup()

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }

                    readGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        readGroup.leave()
                    }

                    readGroup.wait()
                    process.waitUntilExit()
                    if let tmp = tmpExpectPath {
                        try? FileManager.default.removeItem(atPath: tmp)
                    }

                    let stdout = String(data: outData, encoding: .utf8) ?? ""
                    let stderr = String(data: errData, encoding: .utf8) ?? ""

                    continuation.resume(returning: (stdout, process.terminationStatus, stderr))
                } catch {
                    if let tmp = tmpExpectPath {
                        try? FileManager.default.removeItem(atPath: tmp)
                    }
                    continuation.resume(returning: ("", -1, error.localizedDescription))
                }
            }
        }
    }

    private func parseLsLine(_ rawLine: String, parentPath: String) -> FileItem? {
        // Retire d'éventuelles séquences couleur ANSI (ex: serveurs mutualisés OVH avec ls --color)
        let line = rawLine.replacingOccurrences(of: #"\u{001B}\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        guard let firstChar = line.first,
              firstChar == "d" || firstChar == "-" || firstChar == "l" else {
            return nil
        }

        // Lit d'abord 7 tokens : perms(0) links(1) owner(2) group(3) size(4) date1(5) date2(6)
        var tokens: [String] = []
        var idx = line.startIndex
        func readNextToken() -> String? {
            while idx < line.endIndex && line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            let start = idx
            while idx < line.endIndex && !line[idx].isWhitespace {
                idx = line.index(after: idx)
            }
            return start < idx ? String(line[start..<idx]) : nil
        }

        for _ in 0..<7 {
            guard let tok = readNextToken() else { return nil }
            tokens.append(tok)
        }

        // Détecte le format de date ISO à 2 tokens (ex: "2026-12-05 11:22" sur OVH/Debian) vs format 3 tokens ("Dec 5 11:22")
        let isISODate = tokens[5].range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
        let dateStr: String
        if isISODate {
            dateStr = "\(tokens[5]) \(tokens[6])"
        } else {
            guard let tok7 = readNextToken() else { return nil }
            tokens.append(tok7)
            dateStr = "\(tokens[5]) \(tokens[6]) \(tok7)"
        }

        while idx < line.endIndex && line[idx].isWhitespace {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }

        var name = String(line[idx...])
        let perms = tokens[0]
        let isSymlink = perms.hasPrefix("l")
        let isDir = perms.hasPrefix("d") || isSymlink

        if isSymlink, let arrowRange = name.range(of: " -> ") {
            name = String(name[..<arrowRange.lowerBound])
        }

        if name == "." || name == ".." || name.isEmpty {
            return nil
        }

        let owner = tokens[2]
        let size = Int64(tokens[4]) ?? 0
        guard SSHSecurityValidator.isSafeFileName(name) else { return nil }
        let fullPath = joinRemotePath(parentPath, name)

        return FileItem(
            name: name,
            path: fullPath,
            isDirectory: isDir,
            size: size,
            modificationDate: nil,
            displayDate: dateStr,
            permissions: perms,
            owner: owner
        )
    }

    /// Reprise d'un transfert interrompu via rsync (--partial --append-verify) sur la socket ControlMaster, avec fallback automatique sur SCP
    public func transferFileWithResume(
        sourcePath: String,
        destinationPath: String,
        direction: TransferDirection,
        isDirectory: Bool = false,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        onProgressBytes: (@Sendable (Int64) -> Void)? = nil
    ) async -> (success: Bool, error: String?) {
        guard let profile = self.profile else { return (false, "Non connecté") }
        guard let sock = controlSocketPath, FileManager.default.fileExists(atPath: sock) else {
            return await transferFile(
                sourcePath: sourcePath,
                destinationPath: destinationPath,
                direction: direction,
                isDirectory: isDirectory,
                onProcessCreated: onProcessCreated,
                onProgressBytes: onProgressBytes
            )
        }

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let sshCmd = "/usr/bin/ssh -S \(shellSingleQuote(sock)) -p \(profile.port) -o StrictHostKeyChecking=yes -o UserKnownHostsFile=\(shellSingleQuote(HostKeyManager.openSSHKnownHostsPath)) -o LogLevel=ERROR"

        var args = ["-a", "--partial", "--append-verify", "-e", sshCmd]
        if direction == .upload {
            args.append(sourcePath)
            args.append("\(cleanUser)@\(cleanHost):\(destinationPath)")
        } else {
            args.append("\(cleanUser)@\(cleanHost):\(sourcePath)")
            args.append(destinationPath)
        }

        let (ok, err): (Bool, String?) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
                proc.arguments = args
                let errPipe = Pipe()
                proc.standardOutput = Pipe()
                proc.standardError = errPipe

                do {
                    try proc.run()
                    onProcessCreated?(proc)

                    // Suivi de progression sur téléchargement local
                    while proc.isRunning {
                        if direction == .download && !isDirectory,
                           let attrs = try? FileManager.default.attributesOfItem(atPath: destinationPath),
                           let sz = attrs[.size] as? Int64 {
                            onProgressBytes?(sz)
                        }
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                    proc.waitUntilExit()
                    let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if proc.terminationStatus == 0 {
                        continuation.resume(returning: (true, nil))
                    } else {
                        continuation.resume(returning: (false, errStr))
                    }
                } catch {
                    continuation.resume(returning: (false, error.localizedDescription))
                }
            }
        }

        if ok {
            onLog?("[Resume] ✅ Reprise rsync réussie : \((sourcePath as NSString).lastPathComponent)")
            return (true, nil)
        }

        // Si rsync n'est pas installé côté serveur, bascule transparente sur SCP classique
        onLog?("[Resume] rsync indisponible côté serveur (\(err ?? "")), bascule sur SCP...")
        return await transferFile(
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            direction: direction,
            isDirectory: isDirectory,
            onProcessCreated: onProcessCreated,
            onProgressBytes: onProgressBytes
        )
    }

    /// Lit les premiers octets d'un fichier distant pour l'aperçu rapide intégré (~30ms via ControlMaster)
    public func readRemoteFilePreview(path: String, maxBytes: Int = 65536) async -> (content: String, error: String?) {
        guard isConnected else { return ("", "Non connecté") }
        let cmd = "head -c \(maxBytes) \(shellSingleQuote(path))"
        let (out, exitCode, err) = await runWrappedSSHCommand(cmd)
        if exitCode == 0 {
            return (out, nil)
        }
        return ("", err.isEmpty ? "Impossible de lire \(path)" : err)
    }

    /// Exécute une commande shell légère sur la socket SSH multiplexée (utilisé par le Chat Serveur)
    public func runRawSSHCommand(_ cmd: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        guard isConnected else { return ("", -1, "Non connecté") }
        return await runWrappedSSHCommand(cmd)
    }

    /// Récupère les métriques temps réel du serveur (CPU, RAM, Disque, Uptime) pour le HUD du Terminal
    public func fetchServerTelemetry() async -> ServerTelemetry? {
        guard isConnected, let p = profile, !p.isFTP, !useNativeSFTPSubsystem else { return nil }
        let cmd = """
        H=$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo server); \
        L=$(cat /proc/loadavg 2>/dev/null | awk '{print $1}' || uptime | awk -F'load average:' '{print $2}' | awk -F',' '{print $1}' | tr -d ' '); \
        R=$(free -m 2>/dev/null | awk 'NR==2{printf "%s/%s Mo|%.0f", $3, $2, ($2>0 ? ($3*100/$2) : 0)}' || echo "—|0"); \
        D=$(df -h / 2>/dev/null | awk 'NR==2{gsub("%","",$5); printf "%s/%s|%s", $3, $2, $5}' || echo "—|0"); \
        U=$(uptime -p 2>/dev/null | sed 's/^up //' || uptime | sed 's/.*up \\([^,]*\\),.*/\\1/'); \
        printf '%s||%s||%s||%s||%s\\n' "$H" "$L" "$R" "$D" "$U"
        """
        let (out, code, _) = await runWrappedSSHCommand(cmd)
        guard code == 0 else { return nil }
        let line = out.components(separatedBy: .newlines).first(where: { $0.contains("||") }) ?? ""
        let parts = line.components(separatedBy: "||")
        guard parts.count >= 5 else { return nil }
        let ramParts = parts[2].components(separatedBy: "|")
        let diskParts = parts[3].components(separatedBy: "|")
        return ServerTelemetry(
            hostname: parts[0].trimmingCharacters(in: .whitespacesAndNewlines),
            cpuLoad: parts[1].trimmingCharacters(in: .whitespacesAndNewlines),
            ramText: ramParts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "—",
            ramPercent: Double(ramParts.count > 1 ? ramParts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "0") ?? 0,
            diskText: diskParts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "—",
            diskPercent: Double(diskParts.count > 1 ? diskParts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "0") ?? 0,
            uptime: parts[4].trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Lit le contenu complet d'un fichier texte distant pour l'éditeur de code intégré (compatible SFTP, SFTP-only, FTPS & FTP)
    public func readRemoteTextFile(path: String) async -> (content: String, error: String?) {
        guard isConnected else { return ("", "Non connecté") }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("macvise_edit_\(UUID().uuidString)_\((path as NSString).lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = await transferFile(sourcePath: path, destinationPath: tmp.path, direction: .download, isDirectory: false)
        guard res.success else { return ("", res.error ?? "Impossible de télécharger \(path)") }
        if let str = try? String(contentsOf: tmp, encoding: .utf8) {
            return (str, nil)
        }
        if let data = try? Data(contentsOf: tmp), let latin = String(data: data, encoding: .isoLatin1) {
            return (latin, nil)
        }
        return ("", "Fichier binaire ou encodage non supporté.")
    }

    /// Enregistre le contenu modifié depuis l'éditeur de code intégré vers le serveur (compatible SFTP, SFTP-only, FTPS & FTP)
    public func writeRemoteTextFile(path: String, content: String) async -> (success: Bool, error: String?) {
        guard isConnected else { return (false, "Non connecté") }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("macvise_save_\(UUID().uuidString)_\((path as NSString).lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try content.write(to: tmp, atomically: true, encoding: .utf8)
            SSHSecurityValidator.restrictPermissions(path: tmp.path, isDirectory: false)
        } catch {
            return (false, error.localizedDescription)
        }
        let res = await transferFile(sourcePath: tmp.path, destinationPath: path, direction: .upload, isDirectory: false)
        if res.success {
            await refresh()
        }
        return res
    }

    /// Compresse 1 ou plusieurs fichiers/dossiers distants en .zip (SSH direct, ou contournement auto téléchargement→zip→upload pour FTP/FTPS/SFTP-only)
    public func compressItems(_ targetItems: [FileItem], archiveName: String) async -> Bool {
        guard isConnected, let p = profile, !targetItems.isEmpty else { return false }
        var cleanName = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.isEmpty { cleanName = "archive.zip" }
        if !cleanName.lowercased().hasSuffix(".zip") { cleanName += ".zip" }
        guard SSHSecurityValidator.isSafeFileName(cleanName) else {
            self.errorMessage = "Nom d'archive invalide."
            return false
        }

        isLoading = true
        defer { isLoading = false }

        // Mode SSH direct (instantané côté serveur)
        if !p.isFTP && !useNativeSFTPSubsystem {
            let quotedNames = targetItems.map { shellSingleQuote($0.name) }.joined(separator: " ")
            let qArchive = shellSingleQuote(cleanName)
            let pyFallback = """
            python3 -c 'import os,sys,zipfile
            zf=zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED)
            for item in sys.argv[2:]:
             if os.path.isdir(item):
              for r,_,fs in os.walk(item):
               for f in fs:
                fp=os.path.join(r,f); zf.write(fp)
             elif os.path.exists(item):
              zf.write(item)
            zf.close()'
            """
            let cmd = "cd \(shellSingleQuote(currentPath)) && (zip -r \(qArchive) -- \(quotedNames) >/dev/null 2>&1 || \(pyFallback) \(qArchive) \(quotedNames))"
            onLog?("[Archive] Compression distante de \(targetItems.count) élément(s) → \(cleanName)…")
            let (_, code, err) = await runWrappedSSHCommand(cmd)
            if code == 0 {
                onLog?("[Archive] ✅ \(cleanName) créé sur le serveur.")
                await refresh()
                return true
            }
            self.errorMessage = err.isEmpty ? "Échec de la compression distante." : err
            onLog?("[Archive] ❌ \(self.errorMessage ?? "")")
            return false
        }

        // Contournement automatique pour FTP / FTPS / SFTP-only : téléchargement temp → zip local → ré-upload
        onLog?("[Archive] Mode FTP/SFTP-only : téléchargement temporaire de \(targetItems.count) élément(s) pour créer \(cleanName)…")
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("macvise_zip_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        for item in targetItems {
            let localDest = workDir.appendingPathComponent(item.name).path
            let dl = await transferFile(sourcePath: item.path, destinationPath: localDest, direction: .download, isDirectory: item.isDirectory)
            if !dl.success {
                self.errorMessage = dl.error ?? "Échec du téléchargement de \(item.name)"
                return false
            }
        }

        let localZip = workDir.appendingPathComponent(cleanName).path
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = workDir
        zipProc.arguments = ["-r", cleanName] + targetItems.map { $0.name }
        zipProc.standardOutput = Pipe()
        zipProc.standardError = Pipe()
        do {
            try zipProc.run()
            zipProc.waitUntilExit()
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
        guard zipProc.terminationStatus == 0 else {
            self.errorMessage = "Échec de création locale du ZIP."
            return false
        }

        let remoteZip = joinRemotePath(currentPath, cleanName)
        let up = await transferFile(sourcePath: localZip, destinationPath: remoteZip, direction: .upload, isDirectory: false)
        if up.success {
            onLog?("[Archive] ✅ \(cleanName) créé et envoyé sur le serveur.")
            await refresh()
            return true
        }
        self.errorMessage = up.error ?? "Échec de l'envoi de \(cleanName)"
        return false
    }

    /// Décompresse une archive distante (.zip, .tar.gz, .tgz, .tar) dans le dossier courant (SSH direct ou contournement auto FTP/FTPS/SFTP-only)
    public func extractArchive(_ item: FileItem) async -> Bool {
        guard isConnected, let p = profile else { return false }
        let lower = item.name.lowercased()
        let isZip = lower.hasSuffix(".zip")
        let isTar = lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar") || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tar.xz")
        guard isZip || isTar else {
            self.errorMessage = "Format d'archive non supporté."
            return false
        }

        isLoading = true
        defer { isLoading = false }

        // Mode SSH direct
        if !p.isFTP && !useNativeSFTPSubsystem {
            let qName = shellSingleQuote(item.name)
            let extractCmd = isZip
                ? "(unzip -o -- \(qName) >/dev/null 2>&1 || python3 -m zipfile -e \(qName) .)"
                : "tar -xf \(qName)"
            let cmd = "cd \(shellSingleQuote(currentPath)) && \(extractCmd)"
            onLog?("[Archive] Décompression distante de \(item.name)…")
            let (_, code, err) = await runWrappedSSHCommand(cmd)
            if code == 0 {
                onLog?("[Archive] ✅ \(item.name) décompressé dans \(currentPath).")
                await refresh()
                return true
            }
            self.errorMessage = err.isEmpty ? "Échec de la décompression distante." : err
            onLog?("[Archive] ❌ \(self.errorMessage ?? "")")
            return false
        }

        // Contournement automatique pour FTP / FTPS / SFTP-only : téléchargement temp → décompression locale → ré-upload
        onLog?("[Archive] Mode FTP/SFTP-only : téléchargement et décompression locale de \(item.name)…")
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("macvise_unzip_\(UUID().uuidString)", isDirectory: true)
        let outDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: workDir) }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let localArchive = workDir.appendingPathComponent(item.name).path
        let dl = await transferFile(sourcePath: item.path, destinationPath: localArchive, direction: .download, isDirectory: false)
        guard dl.success else {
            self.errorMessage = dl.error ?? "Échec du téléchargement de \(item.name)"
            return false
        }

        let proc = Process()
        proc.currentDirectoryURL = outDir
        if isZip {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            proc.arguments = ["-o", localArchive]
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["-xf", localArchive]
        }
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
        guard proc.terminationStatus == 0 else {
            self.errorMessage = "Échec de la décompression locale de \(item.name)."
            return false
        }

        let entries = (try? FileManager.default.contentsOfDirectory(atPath: outDir.path)) ?? []
        for entry in entries where entry != "__MACOSX" && SSHSecurityValidator.isSafeFileName(entry) {
            let srcPath = outDir.appendingPathComponent(entry).path
            var isDirObj: ObjCBool = false
            FileManager.default.fileExists(atPath: srcPath, isDirectory: &isDirObj)
            let remoteDest = joinRemotePath(currentPath, entry)
            let up = await transferFile(sourcePath: srcPath, destinationPath: remoteDest, direction: .upload, isDirectory: isDirObj.boolValue)
            if !up.success {
                self.errorMessage = up.error ?? "Échec de l'envoi de \(entry)"
                return false
            }
        }
        onLog?("[Archive] ✅ \(item.name) décompressé et envoyé sur le serveur.")
        await refresh()
        return true
    }

    private func joinRemotePath(_ base: String, _ component: String) -> String {
        if base == "/" { return "/\(component)" }
        if base.hasSuffix("/") { return "\(base)\(component)" }
        return "\(base)/\(component)"
    }

    private func shellSingleQuote(_ str: String) -> String {
        return "'" + str.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func escapeForTclDoubleQuotes(_ str: String) -> String {
        return str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
    }

    private nonisolated static func escapeForTclBraces(_ str: String) -> String {
        if str.contains("{") || str.contains("}") || str.hasSuffix("\\") {
            return "\"" + escapeForTclDoubleQuotes(str) + "\""
        }
        return "{\(str)}"
    }

    // MARK: - Sous-système SFTP natif (/usr/bin/sftp -b -) pour serveurs SFTP-only (ex: OVH mutualisé)

    private func sftpDoubleQuote(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func runSFTPBatch(_ batchCommands: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        guard let p = profile else { return ("", -1, "Non connecté") }
        let cleanHost = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = p.port
        let activeSocket = activeControlSocket()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
                var args: [String] = [
                    "-q",
                    "-b", "-",
                    "-P", "\(port)",
                    "-o", "StrictHostKeyChecking=yes",
                    "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
                    "-o", "VerifyHostKeyDNS=no",
                    "-o", "BatchMode=yes"
                ]
                if let sock = activeSocket {
                    args.append(contentsOf: ["-o", "ControlPath=\(sock)", "-o", "ControlMaster=no"])
                } else if p.authMethod == .publicKey {
                    let expandedKey = NSString(string: p.keyPath).expandingTildeInPath
                    args.append(contentsOf: ["-i", expandedKey])
                }
                args.append(contentsOf: ["--", "\(cleanUser)@\(cleanHost)"])
                proc.arguments = args

                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    if let d = batchCommands.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(d)
                    }
                    try? inPipe.fileHandleForWriting.close()

                    var outData = Data()
                    var errData = Data()
                    let grp = DispatchGroup()
                    grp.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        grp.leave()
                    }
                    grp.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        grp.leave()
                    }
                    proc.waitUntilExit()
                    grp.wait()

                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: (outStr, proc.terminationStatus, errStr))
                } catch {
                    continuation.resume(returning: ("", -1, error.localizedDescription))
                }
            }
        }
    }

    // MARK: - Moteur FTP / FTPS (TLS) natif via /usr/bin/curl (--config - sur stdin, zéro fuite ps aux)

    private func ftpURL(for remotePath: String, isDirectory: Bool) -> String {
        guard let p = profile else { return "ftp://127.0.0.1/" }
        let host = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanPath = remotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPath.hasPrefix("/") { cleanPath = "/" + cleanPath }
        if isDirectory && !cleanPath.hasSuffix("/") { cleanPath += "/" }
        let encoded = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
        return "ftp://\(host):\(p.port)\(encoded)"
    }

    private func runFTPCurl(extraArgs: [String], url: String) async -> (stdout: String, exitCode: Int32, stderr: String) {
        guard let p = profile else { return ("", -1, "Non connecté") }
        let user = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = self.password ?? ""
        let useTLS = (p.effectiveProtocol == .ftps)

        let escUser = user.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let escPwd = pwd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let configStdin = "user = \"\(escUser):\(escPwd)\"\n"

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                var args = ["--silent", "--show-error", "--fail", "--connect-timeout", "15", "--config", "-"]
                if useTLS { args.append("--ssl-reqd") }
                args.append(contentsOf: extraArgs)
                args.append(url)
                proc.arguments = args

                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                    if let d = configStdin.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(d)
                    }
                    try? inPipe.fileHandleForWriting.close()

                    var outData = Data()
                    var errData = Data()
                    let grp = DispatchGroup()
                    grp.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        grp.leave()
                    }
                    grp.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        grp.leave()
                    }
                    proc.waitUntilExit()
                    grp.wait()

                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    continuation.resume(returning: (outStr, proc.terminationStatus, errStr))
                } catch {
                    continuation.resume(returning: ("", -1, error.localizedDescription))
                }
            }
        }
    }

    private func transferViaFTP(
        sourcePath: String,
        destinationPath: String,
        direction: TransferDirection,
        isDirectory: Bool,
        onProgressBytes: ((Int64) -> Void)?
    ) async -> (success: Bool, error: String?) {
        if direction == .upload {
            if isDirectory {
                let fm = FileManager.default
                guard let enumerator = fm.enumerator(atPath: sourcePath) else {
                    return (false, "Impossible de parcourir le dossier local.")
                }
                while let rel = enumerator.nextObject() as? String {
                    let localFile = (sourcePath as NSString).appendingPathComponent(rel)
                    var isDirFlag: ObjCBool = false
                    guard fm.fileExists(atPath: localFile, isDirectory: &isDirFlag), !isDirFlag.boolValue else { continue }
                    let remoteFile = joinRemotePath(destinationPath, rel)
                    let url = ftpURL(for: remoteFile, isDirectory: false)
                    let (_, code, err) = await runFTPCurl(extraArgs: ["--ftp-create-dirs", "-T", localFile], url: url)
                    if code != 0 {
                        return (false, err.isEmpty ? "Erreur upload FTP (\(rel))" : err)
                    }
                }
                return (true, nil)
            } else {
                let url = ftpURL(for: destinationPath, isDirectory: false)
                let (_, code, err) = await runFTPCurl(extraArgs: ["--ftp-create-dirs", "-T", sourcePath], url: url)
                if code == 0 {
                    if let sz = (try? FileManager.default.attributesOfItem(atPath: sourcePath)[.size] as? Int64) {
                        onProgressBytes?(sz)
                    }
                    return (true, nil)
                }
                return (false, err.isEmpty ? "Erreur upload FTP (code \(code))" : err)
            }
        } else {
            if isDirectory {
                try? FileManager.default.createDirectory(atPath: destinationPath, withIntermediateDirectories: true)
                let (listOut, listCode, listErr) = await runFTPCurl(extraArgs: [], url: ftpURL(for: sourcePath, isDirectory: true))
                guard listCode == 0 else { return (false, listErr.isEmpty ? "Erreur lecture dossier FTP" : listErr) }
                for rawLine in listOut.components(separatedBy: .newlines) {
                    let clean = rawLine.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
                    guard let entry = parseLsLine(clean, parentPath: sourcePath) else { continue }
                    let subDest = (destinationPath as NSString).appendingPathComponent(entry.name)
                    let res = await transferViaFTP(sourcePath: entry.path, destinationPath: subDest, direction: .download, isDirectory: entry.isDirectory, onProgressBytes: onProgressBytes)
                    if !res.success { return res }
                }
                return (true, nil)
            } else {
                let url = ftpURL(for: sourcePath, isDirectory: false)
                let (_, code, err) = await runFTPCurl(extraArgs: ["-o", destinationPath], url: url)
                if code == 0 {
                    if let sz = (try? FileManager.default.attributesOfItem(atPath: destinationPath)[.size] as? Int64) {
                        onProgressBytes?(sz)
                    }
                    return (true, nil)
                }
                return (false, err.isEmpty ? "Erreur download FTP (code \(code))" : err)
            }
        }
    }
}
