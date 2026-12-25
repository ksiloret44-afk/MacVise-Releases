import Foundation

public enum SyncDirection: String, CaseIterable, Codable, Sendable {
    case localToRemote = "Local → Distant"
    case remoteToLocal = "Distant → Local"
    case bidirectional = "Bidirectionnel (plus récent)"
}

/// Synchronisation de dossiers miroir Local ↔ Distant via rsync sur la socket SSH ControlMaster
@MainActor
public final class FolderSyncManager: ObservableObject {
    @Published public var direction: SyncDirection = .localToRemote
    @Published public var deleteExtraFiles: Bool = false
    @Published public var isRunning: Bool = false
    @Published public var outputLines: [String] = []
    @Published public var summaryText: String = ""

    public init() {}

    public nonisolated static func ensureTrailingSlash(_ path: String) -> String {
        if path.isEmpty || path == "/" { return "/" }
        return path.hasSuffix("/") ? path : "\(path)/"
    }

    public nonisolated static func buildRsyncArgs(
        localDir: String,
        remoteDir: String,
        user: String,
        host: String,
        port: Int,
        controlSocketPath: String?,
        keyPath: String? = nil,
        jumpHost: String? = nil,
        direction: SyncDirection,
        deleteExtra: Bool,
        dryRun: Bool
    ) -> [[String]] {
        let localSlash = ensureTrailingSlash(localDir)
        let remoteSlash = ensureTrailingSlash(remoteDir)
        let remoteSpec = "\(user)@\(host):\(remoteSlash)"

        let khEscaped = "'" + HostKeyManager.openSSHKnownHostsPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var sshParts = [
            "/usr/bin/ssh",
            "-p", "\(port)",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(khEscaped)",
            "-o", "LogLevel=ERROR"
        ]
        if let kp = keyPath, !kp.isEmpty {
            let expanded = NSString(string: kp).expandingTildeInPath
            let esc = "'" + expanded.replacingOccurrences(of: "'", with: "'\\''") + "'"
            sshParts.append(contentsOf: ["-i", esc])
        }
        if let jh = jumpHost, !jh.isEmpty {
            let esc = "'" + jh.replacingOccurrences(of: "'", with: "'\\''") + "'"
            sshParts.append(contentsOf: ["-J", esc])
        }
        if let sock = controlSocketPath, !sock.isEmpty {
            let escaped = "'" + sock.replacingOccurrences(of: "'", with: "'\\''") + "'"
            sshParts.append(contentsOf: ["-S", escaped])
        }
        let sshCmd = sshParts.joined(separator: " ")

        func baseFlags(updateOnly: Bool, allowDelete: Bool) -> [String] {
            var f = ["-avz", "--itemize-changes", "-e", sshCmd]
            if updateOnly { f.append("-u") }
            if allowDelete && deleteExtra { f.append("--delete") }
            if dryRun { f.append("--dry-run") }
            return f
        }

        switch direction {
        case .localToRemote:
            return [baseFlags(updateOnly: false, allowDelete: true) + [localSlash, remoteSpec]]
        case .remoteToLocal:
            return [baseFlags(updateOnly: false, allowDelete: true) + [remoteSpec, localSlash]]
        case .bidirectional:
            // Passe 1 : Local -> Distant (plus récent), Passe 2 : Distant -> Local (plus récent)
            return [
                baseFlags(updateOnly: true, allowDelete: false) + [localSlash, remoteSpec],
                baseFlags(updateOnly: true, allowDelete: false) + [remoteSpec, localSlash]
            ]
        }
    }

    public func runSync(localDir: String, remoteDir: String, remoteFS: RealRemoteFileSystem, dryRun: Bool) async {
        guard let profile = remoteFS.activeProfile, remoteFS.isConnected else {
            summaryText = "Erreur : non connecté au serveur SSH."
            return
        }

        isRunning = true
        outputLines = []
        summaryText = dryRun ? "Analyse des différences en cours…" : "Synchronisation en cours…"

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let passes = Self.buildRsyncArgs(
            localDir: localDir,
            remoteDir: remoteDir,
            user: cleanUser,
            host: cleanHost,
            port: profile.port,
            controlSocketPath: remoteFS.activeControlSocketPath,
            keyPath: profile.authMethod == .publicKey ? profile.keyPath : nil,
            jumpHost: profile.jumpHost.isEmpty ? nil : profile.jumpHost,
            direction: direction,
            deleteExtra: deleteExtraFiles,
            dryRun: dryRun
        )

        var allLines: [String] = []
        var anyError: String? = nil

        for (idx, args) in passes.enumerated() {
            if passes.count > 1 {
                allLines.append(idx == 0 ? "── Passe 1/2 : Local → Distant ──" : "── Passe 2/2 : Distant → Local ──")
            }
            let (out, err, status) = await executeRsync(args: args)
            let parsed = out.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            allLines.append(contentsOf: parsed)
            if status != 0 {
                anyError = err.isEmpty ? "Code de sortie rsync : \(status)" : err
                break
            }
        }

        self.outputLines = allLines
        self.isRunning = false

        if let err = anyError {
            self.summaryText = "❌ Échec : \(err)"
            remoteFS.onLog?("[Sync] Erreur : \(err)")
        } else {
            let changedCount = allLines.filter { !$0.hasPrefix("sending ") && !$0.hasPrefix("receiving ") && !$0.hasPrefix("sent ") && !$0.hasPrefix("total ") && !$0.hasPrefix("──") }.count
            if dryRun {
                self.summaryText = "🔎 Aperçu terminé : \(changedCount) ligne(s) de changement détectée(s)."
            } else {
                self.summaryText = "✅ Synchronisation terminée (\(changedCount) opération(s))."
                remoteFS.onLog?("[Sync] \(self.summaryText)")
                await remoteFS.refresh()
            }
        }
    }

    private nonisolated func executeRsync(args: [String]) async -> (String, String, Int32) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
                proc.arguments = args
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    let outStr = String(data: outData, encoding: .utf8) ?? ""
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    continuation.resume(returning: (outStr, errStr, proc.terminationStatus))
                } catch {
                    continuation.resume(returning: ("", error.localizedDescription, -1))
                }
            }
        }
    }
}
