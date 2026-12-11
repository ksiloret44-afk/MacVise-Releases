import Foundation

public struct KnownHostEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(host):\(port)" }
    public var host: String
    public var port: Int
    public var keyType: String
    public var fingerprint: String
    public var addedAt: Date

    public init(host: String, port: Int, keyType: String, fingerprint: String, addedAt: Date = Date()) {
        self.host = host
        self.port = port
        self.keyType = keyType
        self.fingerprint = fingerprint
        self.addedAt = addedAt
    }
}

public enum HostKeyVerificationResult: Equatable, Sendable {
    case trusted
    case unknown(keyType: String, fingerprint: String)
    case mismatch(expected: String, actual: String, keyType: String)
    case scanUnavailable
}

/// Gestionnaire des empreintes SHA-256 des serveurs SSH (équivalent du Host Key Manager de Bitvise)
@MainActor
public final class HostKeyManager: ObservableObject {
    @Published public var knownHosts: [KnownHostEntry] = []

    private let fileURL: URL

    public init(storageURL: URL? = nil) {
        if let custom = storageURL {
            self.fileURL = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".macvise")
            let dir = appSupport.appendingPathComponent("MacVise", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("known_hosts.json")
        }
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([KnownHostEntry].self, from: data) else {
            knownHosts = []
            return
        }
        knownHosts = decoded
    }

    public func persist() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(knownHosts) {
            try? data.write(to: fileURL, options: .atomic)
            SSHSecurityValidator.restrictPermissions(path: fileURL.path, isDirectory: false)
        }
    }

    public func evaluate(host: String, port: Int, keyType: String, fingerprint: String) -> HostKeyVerificationResult {
        let key = "\(host.trimmingCharacters(in: .whitespacesAndNewlines)):\(port)"
        if let existing = knownHosts.first(where: { $0.id == key }) {
            if existing.fingerprint == fingerprint {
                return .trusted
            } else {
                return .mismatch(expected: existing.fingerprint, actual: fingerprint, keyType: keyType)
            }
        }
        return .unknown(keyType: keyType, fingerprint: fingerprint)
    }

    public func trustAndSave(host: String, port: Int, keyType: String, fingerprint: String) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = "\(cleanHost):\(port)"
        knownHosts.removeAll { $0.id == id }
        knownHosts.append(KnownHostEntry(host: cleanHost, port: port, keyType: keyType, fingerprint: fingerprint))
        persist()
    }

    public func removeEntry(id: String) {
        knownHosts.removeAll { $0.id == id }
        persist()
    }

    /// Interroge le serveur via ssh-keyscan + ssh-keygen pour obtenir l'empreinte SHA-256 réelle
    public func scanAndVerify(host: String, port: Int) async -> HostKeyVerificationResult {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return .scanUnavailable }

        let scanned: (keyType: String, fingerprint: String)? = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let scanProc = Process()
                scanProc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keyscan")
                scanProc.arguments = ["-T", "5", "-p", "\(port)", "-t", "ed25519,rsa,ecdsa", cleanHost]
                let outPipe = Pipe()
                scanProc.standardOutput = outPipe
                scanProc.standardError = Pipe()

                do {
                    try scanProc.run()
                    scanProc.waitUntilExit()
                    let scanData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    guard !scanData.isEmpty else {
                        cont.resume(returning: nil)
                        return
                    }

                    // Calculer l'empreinte SHA-256 avec ssh-keygen -lf -
                    let fpProc = Process()
                    fpProc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
                    fpProc.arguments = ["-lf", "-"]
                    let inPipe = Pipe()
                    let fpOut = Pipe()
                    fpProc.standardInput = inPipe
                    fpProc.standardOutput = fpOut
                    fpProc.standardError = Pipe()
                    try fpProc.run()
                    inPipe.fileHandleForWriting.write(scanData)
                    try? inPipe.fileHandleForWriting.close()
                    fpProc.waitUntilExit()

                    let fpText = String(data: fpOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    // Format typique: "256 SHA256:xxxx host (ED25519)"
                    if let firstLine = fpText.components(separatedBy: .newlines).first(where: { $0.contains("SHA256:") }) {
                        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
                        if parts.count >= 2 {
                            let fp = String(parts[1])
                            let type = parts.last.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "()")) } ?? "SSH"
                            cont.resume(returning: (type, fp))
                            return
                        }
                    }
                    cont.resume(returning: nil)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }

        guard let info = scanned else {
            return .scanUnavailable
        }
        return evaluate(host: cleanHost, port: port, keyType: info.keyType, fingerprint: info.fingerprint)
    }
}
