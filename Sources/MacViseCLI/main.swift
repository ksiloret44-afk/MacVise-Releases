import Foundation

/// MacVise CLI — Équivalent macOS de Bitvise sexec / sftpc
/// Lit automatiquement les profils enregistrés dans MacVise et le Trousseau macOS.
@main
struct MacViseCLI {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else {
            printUsage()
            exit(0)
        }

        let store = ProfileStore()

        switch cmd {
        case "help", "-h", "--help":
            printUsage()

        case "version", "-v", "--version":
            print("macvise-cli 2.2.9 (Universel macOS)")

        case "list", "ls":
            if store.profiles.isEmpty {
                print("Aucun profil enregistré dans MacVise.")
                exit(0)
            }
            print("Profils MacVise enregistrés :")
            for p in store.profiles {
                let jump = p.jumpHost.isEmpty ? "" : " via \(p.jumpHost)"
                print("  • \(p.name)  (\(p.username)@\(p.host):\(p.port) — \(p.authMethod.rawValue)\(jump))")
            }

        case "exec":
            guard args.count >= 3 else {
                print("Usage: macvise exec <profil> \"<commande>\"")
                exit(1)
            }
            let profile = findProfile(named: args[1], in: store)
            let remoteCmd = args.dropFirst(2).joined(separator: " ")
            let pwd = profile.rememberPassword ? store.loadPasswordFromKeychain(profileId: profile.id) : nil
            let code = runSSHExec(profile: profile, password: pwd, command: remoteCmd)
            exit(code)

        case "upload", "put":
            guard args.count >= 4 else {
                print("Usage: macvise upload <profil> <chemin_local> <chemin_distant>")
                exit(1)
            }
            let profile = findProfile(named: args[1], in: store)
            let pwd = profile.rememberPassword ? store.loadPasswordFromKeychain(profileId: profile.id) : nil
            let code = runTransfer(profile: profile, password: pwd, local: args[2], remote: args[3], isUpload: true)
            exit(code)

        case "download", "get":
            guard args.count >= 4 else {
                print("Usage: macvise download <profil> <chemin_distant> <chemin_local>")
                exit(1)
            }
            let profile = findProfile(named: args[1], in: store)
            let pwd = profile.rememberPassword ? store.loadPasswordFromKeychain(profileId: profile.id) : nil
            let code = runTransfer(profile: profile, password: pwd, local: args[3], remote: args[2], isUpload: false)
            exit(code)

        case "sync":
            guard args.count >= 4 else {
                print("Usage: macvise sync <profil> <dossier_local> <dossier_distant> [--delete] [--dry-run]")
                exit(1)
            }
            let profile = findProfile(named: args[1], in: store)
            let deleteFlag = args.contains("--delete")
            let dryRunFlag = args.contains("--dry-run")
            let code = runRsync(profile: profile, localDir: args[2], remoteDir: args[3], deleteExtra: deleteFlag, dryRun: dryRunFlag)
            exit(code)

        default:
            print("Commande inconnue : \(cmd)")
            printUsage()
            exit(1)
        }
    }

    @MainActor
    static func findProfile(named query: String, in store: ProfileStore) -> SSHProfile {
        if let exact = store.profiles.first(where: { $0.name.caseInsensitiveCompare(query) == .orderedSame }) {
            return exact
        }
        if let byHost = store.profiles.first(where: { $0.host.caseInsensitiveCompare(query) == .orderedSame }) {
            return byHost
        }
        fputs("❌ Profil '\(query)' introuvable. Utilise 'macvise list' pour voir tes profils.\n", stderr)
        exit(1)
    }

    static func sshBaseArgs(profile: SSHProfile, forSCP: Bool) -> [String] {
        if let err = SSHSecurityValidator.validateProfile(profile) {
            fputs("❌ Profil invalide : \(err)\n", stderr)
            exit(1)
        }
        var a = [
            forSCP ? "-P" : "-p", "\(profile.port)",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
            "-o", "LogLevel=ERROR"
        ]
        if !profile.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            a.append(contentsOf: ["-J", profile.jumpHost])
        }
        if !forSCP && profile.enableAgentForwarding {
            a.append("-A")
        }
        if profile.authMethod == .publicKey {
            let keyPath = NSString(string: profile.keyPath).expandingTildeInPath
            a.append(contentsOf: ["-i", keyPath])
        }
        return a
    }

    static func runWithPTY(binary: String, args: [String], password: String?) -> Int32 {
        let bridge = """
        import os, sys, pty, select
        pwd = os.environ.pop("MACVISE_SSH_PASS", "")
        binary = sys.argv[1]
        cmd_args = sys.argv[2:]
        pid, fd = pty.fork()
        if pid == 0:
            os.execv(binary, [binary] + cmd_args)
            os._exit(127)
        pwd_sent = False
        buf = b""
        while True:
            r, _, _ = select.select([fd], [], [], 0.2)
            if fd in r:
                try:
                    data = os.read(fd, 4096)
                except OSError:
                    break
                if not data:
                    break
                if not pwd_sent and pwd:
                    buf = (buf + data)[-512:]
                    low = buf.lower()
                    if b"yes/no" in low:
                        os.write(fd, b"yes\\r")
                        buf = b""
                        continue
                    elif b"password:" in low or (b"passphrase" in low and b":" in low):
                        os.write(fd, (pwd + "\\r").encode("utf-8"))
                        pwd_sent = True
                        buf = b""
                        continue
                os.write(sys.stdout.fileno(), data)
        _, status = os.waitpid(pid, 0)
        sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", bridge, binary] + args
        var env = ProcessInfo.processInfo.environment
        if let p = password, !p.isEmpty { env["MACVISE_SSH_PASS"] = p }
        proc.environment = env
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            fputs("❌ Erreur exécution : \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func runSSHExec(profile: SSHProfile, password: String?, command: String) -> Int32 {
        let args = sshBaseArgs(profile: profile, forSCP: false) + ["--", "\(profile.username)@\(profile.host)", command]
        return runWithPTY(binary: "/usr/bin/ssh", args: args, password: password)
    }

    static func runTransfer(profile: SSHProfile, password: String?, local: String, remote: String, isUpload: Bool) -> Int32 {
        var args = ["-r"] + sshBaseArgs(profile: profile, forSCP: true) + ["--"]
        if isUpload {
            args.append(contentsOf: [local, "\(profile.username)@\(profile.host):\(remote)"])
        } else {
            args.append(contentsOf: ["\(profile.username)@\(profile.host):\(remote)", local])
        }
        return runWithPTY(binary: "/usr/bin/scp", args: args, password: password)
    }

    static func runRsync(profile: SSHProfile, localDir: String, remoteDir: String, deleteExtra: Bool, dryRun: Bool) -> Int32 {
        if let err = SSHSecurityValidator.validateProfile(profile) {
            fputs("❌ Profil invalide : \(err)\n", stderr)
            exit(1)
        }
        let khEsc = "'" + HostKeyManager.openSSHKnownHostsPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        var sshParts = ["/usr/bin/ssh", "-p", "\(profile.port)", "-o", "StrictHostKeyChecking=accept-new", "-o", "UserKnownHostsFile=\(khEsc)"]
        if profile.authMethod == .publicKey {
            let keyPath = NSString(string: profile.keyPath).expandingTildeInPath
            sshParts.append(contentsOf: ["-i", keyPath])
        }
        var args = ["-avz", "--partial", "--itemize-changes", "-e", sshParts.joined(separator: " ")]
        if deleteExtra { args.append("--delete") }
        if dryRun { args.append("--dry-run") }
        let src = localDir.hasSuffix("/") ? localDir : "\(localDir)/"
        let dst = remoteDir.hasSuffix("/") ? remoteDir : "\(remoteDir)/"
        args.append(contentsOf: [src, "\(profile.username)@\(profile.host):\(dst)"])

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
        proc.arguments = args
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            fputs("❌ Erreur rsync : \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    static func printUsage() {
        print("""
        MacVise CLI v2.0 — Automatisation SSH / SFTP / Sync (MacVise)

        Commandes :
          macvise list                                            Liste les profils MacVise
          macvise exec <profil> "<commande>"                      Exécute une commande SSH distante
          macvise upload <profil> <local> <distant>               Envoie un fichier/dossier (SCP)
          macvise download <profil> <distant> <local>             Télécharge un fichier/dossier (SCP)
          macvise sync <profil> <localDir> <remoteDir> [--delete] [--dry-run]
          macvise version                                         Affiche la version
        """)
    }
}
