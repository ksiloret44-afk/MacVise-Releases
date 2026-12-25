import Foundation

/// Gère le Proxy SOCKS5 dynamique (-D) et les redirections de ports C2S (-L) / S2C (-R) exactement comme Bitvise
@MainActor
public final class SSHTunnelManager: ObservableObject {
    @Published public var isSocksActive: Bool = false
    @Published public var socksStatus: String = "Arrêté"
    @Published public var activeRuleIds: Set<UUID> = []
    @Published public var tunnelLogs: [String] = []

    public var onLog: ((String) -> Void)?

    private var socksProcess: Process?
    private var socksStdin: Pipe?
    private var ruleProcesses: [UUID: (Process, Pipe)] = [:]

    private var currentProfile: SSHProfile?
    private var currentPassword: String?

    public init() {}

    public func configure(profile: SSHProfile, password: String?) {
        self.currentProfile = profile
        self.currentPassword = password
    }

    public func startSocks(port: Int) {
        stopSocks()
        guard let p = currentProfile else { return }

        let extraArgs = ["-D", "127.0.0.1:\(port)"]
        if let (proc, pipe) = launchTunnelProcess(profile: p, password: currentPassword, tunnelArgs: extraArgs, label: "SOCKS5 :\(port)") {
            socksProcess = proc
            socksStdin = pipe
            isSocksActive = true
            socksStatus = "Actif sur 127.0.0.1:\(port)"
            log("[SOCKS5] ✅ Proxy SOCKS5 démarré sur 127.0.0.1:\(port)")
        } else {
            socksStatus = "Erreur de démarrage"
        }
    }

    public func stopSocks() {
        try? socksStdin?.fileHandleForWriting.close()
        if let proc = socksProcess, proc.isRunning {
            proc.terminate()
        }
        socksProcess = nil
        socksStdin = nil
        if isSocksActive {
            log("[SOCKS5] Proxy arrêté.")
        }
        isSocksActive = false
        socksStatus = "Arrêté"
    }

    public func startRule(_ rule: PortForwardRule) {
        stopRule(id: rule.id)
        guard let p = currentProfile else { return }

        let flag = (rule.direction == .c2s) ? "-L" : "-R"
        let spec = "\(rule.listenHost):\(rule.listenPort):\(rule.targetHost):\(rule.targetPort)"
        if let (proc, pipe) = launchTunnelProcess(profile: p, password: currentPassword, tunnelArgs: [flag, spec], label: rule.name) {
            ruleProcesses[rule.id] = (proc, pipe)
            activeRuleIds.insert(rule.id)
            log("[Tunnel] ✅ \(rule.name) (\(flag) \(spec)) démarré")
        }
    }

    public func stopRule(id: UUID) {
        if let (proc, pipe) = ruleProcesses.removeValue(forKey: id) {
            try? pipe.fileHandleForWriting.close()
            if proc.isRunning { proc.terminate() }
            log("[Tunnel] Tunnel arrêté.")
        }
        activeRuleIds.remove(id)
    }

    public func stopAll() {
        stopSocks()
        for id in Array(ruleProcesses.keys) {
            stopRule(id: id)
        }
    }

    private func log(_ msg: String) {
        tunnelLogs.append(msg)
        onLog?(msg)
    }

    private func launchTunnelProcess(
        profile p: SSHProfile,
        password: String?,
        tunnelArgs: [String],
        label: String
    ) -> (Process, Pipe)? {
        let cleanHost = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyPath = NSString(string: p.keyPath).expandingTildeInPath

        var sshArgs = [
            "-N",
            "-p", "\(p.port)",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
            "-o", "VerifyHostKeyDNS=no",
            "-o", "LogLevel=ERROR",
            "-o", "ServerAliveInterval=30"
        ]
        let cleanJump = p.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanJump.isEmpty {
            sshArgs.append(contentsOf: ["-J", cleanJump])
        }
        sshArgs.append(contentsOf: tunnelArgs)
        if p.authMethod == .publicKey {
            sshArgs.append(contentsOf: ["-i", keyPath, "-o", "BatchMode=yes"])
        } else if p.authMethod == .password {
            sshArgs.append(contentsOf: ["-o", "PreferredAuthentications=password,keyboard-interactive"])
        }
        guard SSHSecurityValidator.validateProfile(p) == nil else {
            onLog?("[Sécurité Tunnel] Profil SSH invalide.")
            return nil
        }
        sshArgs.append("--")
        sshArgs.append("\(cleanUser)@\(cleanHost)")

        let bridge = """
        import os, sys, pty, select, signal

        pwd = os.environ.pop("MACVISE_SSH_PASS", "")
        ssh_args = sys.argv[1:]

        pid, fd = pty.fork()
        if pid == 0:
            os.execv("/usr/bin/ssh", ["/usr/bin/ssh"] + ssh_args)
            os._exit(127)

        pwd_sent = False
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
                    if not pwd_sent and pwd:
                        buf = (buf + data)[-512:]
                        low = buf.lower()
                        if (not yes_sent) and (b"yes/no" in low):
                            os.write(fd, b"yes\\r")
                            yes_sent = True
                            buf = b""
                        elif (b"password:" in low) or (b"passphrase" in low and b":" in low):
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
        proc.arguments = ["-u", "-c", bridge] + sshArgs

        var env = ProcessInfo.processInfo.environment
        if p.authMethod == .password, let pwd = password, !pwd.isEmpty {
            env["MACVISE_SSH_PASS"] = pwd
        }
        proc.environment = env

        let inPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()

        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.socksProcess === proc {
                    self.isSocksActive = false
                    self.socksStatus = "Arrêté"
                    self.socksProcess = nil
                }
                for (rid, pair) in self.ruleProcesses where pair.0 === proc {
                    self.ruleProcesses.removeValue(forKey: rid)
                    self.activeRuleIds.remove(rid)
                }
            }
        }

        do {
            try proc.run()
            return (proc, inPipe)
        } catch {
            log("[Tunnel Erreur] \(label) : \(error.localizedDescription)")
            return nil
        }
    }
}
