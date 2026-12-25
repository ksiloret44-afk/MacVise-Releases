import Darwin
import Foundation

/// Gère une vraie session SSH interactive persistante (PTY réel via pty.fork)
@MainActor
public final class SSHTerminalSession: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var statusText: String = "Déconnecté"

    public let emulator: TerminalEmulator
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var resizeFilePath: String?
    private var lastProfile: SSHProfile?
    private var lastPassword: String?

    public init(rows: Int = 28, cols: Int = 100) {
        self.emulator = TerminalEmulator(rows: rows, cols: cols)
    }

    public func start(profile: SSHProfile, password: String?, otpCode: String? = nil) {
        stop()
        if let err = SSHSecurityValidator.validateProfile(profile) {
            statusText = "Erreur sécurité : \(err)"
            return
        }

        self.lastProfile = profile
        self.lastPassword = password
        emulator.reset()

        let cleanHost = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = profile.port
        let authMethod = profile.authMethod
        let keyPath = NSString(string: profile.keyPath).expandingTildeInPath

        let resizePath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("macvise_win_\(UUID().uuidString).txt")
        self.resizeFilePath = resizePath
        try? "\(emulator.rows) \(emulator.cols)".write(toFile: resizePath, atomically: true, encoding: .utf8)

        let bridgeScript = """
        import os, sys, pty, select, signal, struct, fcntl, termios

        pwd = os.environ.pop("MACVISE_SSH_PASS", "")
        otp = os.environ.pop("MACVISE_SSH_OTP", "")
        resize_file = os.environ.pop("MACVISE_RESIZE_FILE", "")
        init_rows = int(os.environ.pop("MACVISE_INIT_ROWS", "24"))
        init_cols = int(os.environ.pop("MACVISE_INIT_COLS", "80"))
        ssh_args = sys.argv[1:]

        pid, fd = pty.fork()
        if pid == 0:
            os.environ["TERM"] = "xterm-256color"
            os.environ["LANG"] = "en_US.UTF-8"
            os.environ["LC_ALL"] = "en_US.UTF-8"
            os.execv("/usr/bin/ssh", ["/usr/bin/ssh"] + ssh_args)
            os._exit(127)

        def set_winsize(r, c):
            try:
                fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", r, c, 0, 0))
            except Exception:
                pass

        set_winsize(init_rows, init_cols)

        def handle_winch(signum, frame):
            try:
                with open(resize_file, "r") as f:
                    parts = f.read().strip().split()
                    if len(parts) == 2:
                        set_winsize(int(parts[0]), int(parts[1]))
            except Exception:
                pass

        signal.signal(signal.SIGWINCH, handle_winch)

        pwd_sent = False
        otp_sent = False
        yes_sent = False
        auth_buf = b""
        stdin_fd = sys.stdin.fileno()
        stdout_fd = sys.stdout.fileno()

        try:
            while True:
                rlist, _, _ = select.select([stdin_fd, fd], [], [], 0.2)
                if fd in rlist:
                    try:
                        data = os.read(fd, 8192)
                    except OSError:
                        break
                    if not data:
                        break

                    if (not pwd_sent and pwd) or (not otp_sent and otp):
                        auth_buf = (auth_buf + data)[-512:]
                        low = auth_buf.lower()
                        if (not yes_sent) and (b"yes/no" in low):
                            os.write(fd, b"yes\\r")
                            yes_sent = True
                            auth_buf = b""
                        elif (not otp_sent) and otp and (b"verification code" in low or b"one-time" in low or b"otp" in low or b"passcode" in low or b"authenticator" in low):
                            os.write(fd, (otp + "\\r").encode("utf-8"))
                            otp_sent = True
                            auth_buf = b""
                            continue
                        elif (not pwd_sent) and pwd and ((b"password:" in low) or (b"passphrase" in low and b":" in low)):
                            os.write(fd, (pwd + "\\r").encode("utf-8"))
                            pwd_sent = True
                            auth_buf = b""
                            continue

                    os.write(stdout_fd, data)

                if stdin_fd in rlist:
                    try:
                        inp = os.read(stdin_fd, 4096)
                    except OSError:
                        break
                    if not inp:
                        break
                    os.write(fd, inp)
        finally:
            try:
                os.kill(pid, signal.SIGHUP)
            except Exception:
                pass
            try:
                os.waitpid(pid, os.WNOHANG)
            except Exception:
                pass
            try:
                os.close(fd)
            except Exception:
                pass
        """

        var sshArgs: [String] = [
            "-tt",
            "-p", "\(port)",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UserKnownHostsFile=\(HostKeyManager.openSSHKnownHostsPath)",
            "-o", "VerifyHostKeyDNS=no",
            "-o", "LogLevel=ERROR",
            "-o", "ServerAliveInterval=30"
        ]
        let cleanJump = profile.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanJump.isEmpty {
            sshArgs.append(contentsOf: ["-J", cleanJump])
        }
        if profile.enableAgentForwarding {
            sshArgs.append("-A")
        }
        if authMethod == .publicKey {
            sshArgs.append(contentsOf: ["-i", keyPath])
        } else if authMethod == .password {
            sshArgs.append(contentsOf: ["-o", "PreferredAuthentications=password,keyboard-interactive"])
        } else if authMethod == .keyboardInteractive {
            sshArgs.append(contentsOf: ["-o", "PreferredAuthentications=keyboard-interactive,password"])
        }
        sshArgs.append("--")
        sshArgs.append("\(cleanUser)@\(cleanHost)")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", bridgeScript] + sshArgs

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["MACVISE_RESIZE_FILE"] = resizePath
        env["MACVISE_INIT_ROWS"] = "\(emulator.rows)"
        env["MACVISE_INIT_COLS"] = "\(emulator.cols)"
        if let pwd = password, !pwd.isEmpty {
            env["MACVISE_SSH_PASS"] = pwd
        }
        if let otp = otpCode, !otp.isEmpty {
            env["MACVISE_SSH_OTP"] = otp
        }
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe
        self.process = proc

        statusText = "Connexion à \(cleanUser)@\(cleanHost):\(port)..."
        if let msg = "Connexion SSH interactive à \(cleanUser)@\(cleanHost):\(port)...\r\n".data(using: .utf8) {
            emulator.feed(msg)
        }

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isRunning = false
                    self.statusText = "Session fermée"
                    if let endMsg = "\r\n[Session SSH terminée]\r\n".data(using: .utf8) {
                        self.emulator.feed(endMsg)
                    }
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.statusText.hasPrefix("Connexion") {
                    self.statusText = "Connecté (Terminal interactif)"
                }
                self.emulator.feed(data)
            }
        }

        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isRunning = false
                self.statusText = "Déconnecté"
                if let rpath = self.resizeFilePath {
                    try? FileManager.default.removeItem(atPath: rpath)
                }
            }
        }

        do {
            try proc.run()
            self.isRunning = true
        } catch {
            self.isRunning = false
            self.statusText = "Erreur: \(error.localizedDescription)"
            if let errData = "Erreur lancement terminal: \(error.localizedDescription)\r\n".data(using: .utf8) {
                emulator.feed(errData)
            }
        }
    }

    public func reconnect() {
        if let p = lastProfile {
            start(profile: p, password: lastPassword)
        }
    }

    public func sendBytes(_ data: Data) {
        guard isRunning, let handle = stdinPipe?.fileHandleForWriting else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            // Pipe fermé
        }
    }

    public func sendString(_ str: String) {
        if let data = str.data(using: .utf8) {
            sendBytes(data)
        }
    }

    public func resize(rows: Int, cols: Int) {
        let r = max(4, rows)
        let c = max(10, cols)
        emulator.resize(rows: r, cols: c)

        if let rpath = resizeFilePath {
            try? "\(r) \(c)".write(toFile: rpath, atomically: true, encoding: .utf8)
        }
        if let pid = process?.processIdentifier, isRunning {
            kill(pid, SIGWINCH)
        }
    }

    public func stop() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe?.fileHandleForWriting.close()
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        if let rpath = resizeFilePath {
            try? FileManager.default.removeItem(atPath: rpath)
            resizeFilePath = nil
        }
        isRunning = false
        statusText = "Déconnecté"
    }

    /// Ouvre aussi une fenêtre Terminal.app macOS dédiée (comme le bouton "New terminal console" de Bitvise)
    public func openExternalTerminal() {
        guard let p = lastProfile else { return }
        let cleanHost = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let khPath = shQuote(HostKeyManager.openSSHKnownHostsPath)
        var sshCmd = "ssh -p \(p.port) -o StrictHostKeyChecking=yes -o UserKnownHostsFile=\(khPath)"
        if p.authMethod == .publicKey {
            let expandedKey = NSString(string: p.keyPath).expandingTildeInPath
            sshCmd += " -i \(shQuote(expandedKey))"
        }
        sshCmd += " -- \(shQuote("\(cleanUser)@\(cleanHost)"))"

        let asEscaped = sshCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = """
        tell application "Terminal"
            activate
            do script "\(asEscaped)"
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        try? proc.run()
    }
}
