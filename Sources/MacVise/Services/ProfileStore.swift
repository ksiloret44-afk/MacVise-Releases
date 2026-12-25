import CommonCrypto
import CryptoKit
import Foundation
import IOKit
import Security

/// Gestionnaire persistant des profils SSH (JSON) + stockage sécurisé des mots de passe dans le Trousseau macOS (Keychain)
@MainActor
public final class ProfileStore: ObservableObject {
    @Published public var profiles: [SSHProfile] = []
    @Published public var selectedProfileId: UUID? = nil

    private let keychainService = "com.gemini.macvise.ssh"
    private let fileURL: URL
    private let vaultURL: URL
    private let saltURL: URL
    private var vaultCache: [String: String] = [:]

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".macvise")
        let dir = appSupport.appendingPathComponent("MacVise", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SSHSecurityValidator.restrictPermissions(path: dir.path, isDirectory: true)
        self.fileURL = dir.appendingPathComponent("profiles.json")
        self.vaultURL = dir.appendingPathComponent("vault.enc")
        self.saltURL = dir.appendingPathComponent(".vault_salt")
        loadVault()
        loadProfiles()
    }

    public func loadProfiles() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SSHProfile].self, from: data) else {
            self.profiles = []
            return
        }
        self.profiles = decoded
        if selectedProfileId == nil {
            selectedProfileId = profiles.first?.id
        }
    }

    public func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(profiles) {
            try? data.write(to: fileURL, options: .atomic)
            SSHSecurityValidator.restrictPermissions(path: fileURL.path, isDirectory: false)
        }
    }

    public func saveProfile(_ profile: SSHProfile, password: String) {
        var updated = profile
        if updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.name = "\(updated.username)@\(updated.host)"
        }

        if let idx = profiles.firstIndex(where: { $0.id == updated.id }) {
            profiles[idx] = updated
        } else {
            profiles.append(updated)
        }
        selectedProfileId = updated.id
        persist()

        if updated.rememberPassword && !password.isEmpty {
            savePasswordToKeychain(profileId: updated.id, password: password)
        } else if !updated.rememberPassword {
            deletePasswordFromKeychain(profileId: updated.id)
        }
    }

    public func deleteProfile(id: UUID) {
        profiles.removeAll { $0.id == id }
        deletePasswordFromKeychain(profileId: id)
        if selectedProfileId == id {
            selectedProfileId = profiles.first?.id
        }
        persist()
    }

    public func duplicateProfile(_ profile: SSHProfile) -> SSHProfile {
        var copy = profile
        copy.id = UUID()
        copy.name = "\(profile.name) (copie)"
        let pwd = loadPasswordFromKeychain(profileId: profile.id) ?? ""
        saveProfile(copy, password: pwd)
        return copy
    }

    // MARK: - Coffre-fort chiffré AES-256-GCM (CryptoKit, lié à l'UUID matériel du Mac — zéro popup Trousseau aux MAJ)

    private static func machineHardwareUUID() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return NSUserName() }
        defer { IOObjectRelease(service) }
        if let cfVal = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            return cfVal
        }
        return NSUserName()
    }

    private func deriveVaultKey() -> SymmetricKey {
        var saltData: Data
        if let existing = try? Data(contentsOf: saltURL), existing.count >= 32 {
            saltData = existing
        } else {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            saltData = Data(bytes)
            try? saltData.write(to: saltURL, options: .atomic)
            SSHSecurityValidator.restrictPermissions(path: saltURL.path, isDirectory: false)
        }
        var material = Data("MacViseVaultV1|\(Self.machineHardwareUUID())|\(NSUserName())|".utf8)
        material.append(saltData)
        let digest = SHA256.hash(data: material)
        return SymmetricKey(data: digest)
    }

    private func loadVault() {
        guard let sealedData = try? Data(contentsOf: vaultURL), !sealedData.isEmpty else {
            vaultCache = [:]
            return
        }
        do {
            let box = try AES.GCM.SealedBox(combined: sealedData)
            let plain = try AES.GCM.open(box, using: deriveVaultKey())
            if let decoded = try? JSONDecoder().decode([String: String].self, from: plain) {
                vaultCache = decoded
            }
        } catch {
            vaultCache = [:]
        }
    }

    private func persistVault() {
        guard let plain = try? JSONEncoder().encode(vaultCache) else { return }
        if let box = try? AES.GCM.seal(plain, using: deriveVaultKey()),
           let combined = box.combined {
            try? combined.write(to: vaultURL, options: .atomic)
            SSHSecurityValidator.restrictPermissions(path: vaultURL.path, isDirectory: false)
        }
    }

    private static let keychainService = "fr.macvise.passwords"

    public func savePasswordToKeychain(profileId: UUID, password: String) {
        let account = profileId.uuidString
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess {
            if vaultCache.removeValue(forKey: account) != nil {
                persistVault()
            }
        } else {
            vaultCache[account] = password
            persistVault()
        }
    }

    public func loadPasswordFromKeychain(profileId: UUID) -> String? {
        let account = profileId.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return vaultCache[account]
    }

    public func deletePasswordFromKeychain(profileId: UUID) {
        let account = profileId.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        if vaultCache.removeValue(forKey: account) != nil {
            persistVault()
        }
    }

    // MARK: - Import / Export Profils (JSON & ~/.ssh/config)

    public func exportProfilesJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(profiles)
    }

    @discardableResult
    public func importProfilesJSON(_ data: Data) -> Int {
        guard let imported = try? JSONDecoder().decode([SSHProfile].self, from: data) else { return 0 }
        var added = 0
        for item in imported {
            if !profiles.contains(where: { $0.host == item.host && $0.port == item.port && $0.username == item.username }) {
                var copy = item
                copy.id = UUID()
                profiles.append(copy)
                added += 1
            }
        }
        if added > 0 { persist() }
        return added
    }

    public nonisolated static func parseSSHConfig(_ content: String) -> [SSHProfile] {
        var result: [SSHProfile] = []
        var currentAlias: String? = nil
        var hostName: String? = nil
        var user: String = "root"
        var port: Int = 22
        var identityFile: String? = nil
        var proxyJump: String = ""

        func flush() {
            guard let alias = currentAlias, !alias.contains("*"), !alias.contains("?") else { return }
            let targetHost = hostName ?? alias
            guard !targetHost.isEmpty else { return }
            let auth: AuthMethod = (identityFile != nil) ? .publicKey : .password
            let p = SSHProfile(
                name: alias,
                host: targetHost,
                port: port,
                username: user,
                authMethod: auth,
                keyPath: identityFile ?? "~/.ssh/id_ed25519",
                jumpHost: proxyJump
            )
            result.append(p)
        }

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespaces)

            switch key {
            case "host":
                flush()
                currentAlias = val.split(separator: " ").first.map(String.init)
                hostName = nil
                user = "root"
                port = 22
                identityFile = nil
                proxyJump = ""
            case "hostname":
                hostName = val
            case "user":
                user = val
            case "port":
                port = Int(val) ?? 22
            case "identityfile":
                identityFile = val
            case "proxyjump":
                proxyJump = val
            default:
                break
            }
        }
        flush()
        return result
    }

    @discardableResult
    public func importFromUserSSHConfig() -> Int {
        let cfgURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh")
            .appendingPathComponent("config")
        guard let text = try? String(contentsOf: cfgURL, encoding: .utf8) else { return 0 }
        let parsed = Self.parseSSHConfig(text)
        var added = 0
        for item in parsed {
            if !profiles.contains(where: { $0.host == item.host && $0.port == item.port && $0.username == item.username }) {
                profiles.append(item)
                added += 1
            }
        }
        if added > 0 { persist() }
        return added
    }

    // MARK: - Export / Import Coffre-fort Chiffré (.macvise — compatible Mac ↔ Windows)

    private struct MacViseVaultEntry: Codable {
        var name: String
        var host: String
        var port: Int
        var username: String
        var `protocol`: String // "sftp", "ftps", "ftp"
        var authMethod: String // "password", "publicKey", "keyboardInteractive"
        var keyPath: String
        var initialRemoteDir: String
        var jumpHost: String
        var remoteBookmarks: [String]
        var password: String
    }

    private struct MacViseVaultPayload: Codable {
        var version: Int
        var exportedAt: String
        var profiles: [MacViseVaultEntry]
    }

    private struct MacViseVaultEnvelope: Codable {
        var format: String
        var kdf: String
        var iterations: Int
        var salt: String
        var nonce: String
        var tag: String
        var ciphertext: String
    }

    private static func derivePBKDF2Key(passphrase: String, salt: Data, iterations: Int) -> SymmetricKey? {
        guard let passData = passphrase.data(using: .utf8) else { return nil }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = passData.withUnsafeBytes { passBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                    passData.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations),
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return SymmetricKey(data: Data(derived))
    }

    public func exportEncryptedVault(passphrase: String) -> Data? {
        guard passphrase.count >= 4 else { return nil }
        var saltBytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else { return nil }
        let salt = Data(saltBytes)
        let iterations = 100_000
        guard let key = Self.derivePBKDF2Key(passphrase: passphrase, salt: salt, iterations: iterations) else { return nil }

        let entries: [MacViseVaultEntry] = profiles.map { p in
            let protoStr: String
            switch p.effectiveProtocol {
            case .sftp: protoStr = "sftp"
            case .ftps: protoStr = "ftps"
            case .ftp: protoStr = "ftp"
            }
            let authStr: String
            switch p.authMethod {
            case .password: authStr = "password"
            case .publicKey: authStr = "publicKey"
            case .keyboardInteractive: authStr = "keyboardInteractive"
            }
            return MacViseVaultEntry(
                name: p.name,
                host: p.host,
                port: p.port,
                username: p.username,
                protocol: protoStr,
                authMethod: authStr,
                keyPath: p.keyPath,
                initialRemoteDir: p.initialRemoteDir,
                jumpHost: p.jumpHost,
                remoteBookmarks: p.remoteBookmarks,
                password: loadPasswordFromKeychain(profileId: p.id) ?? ""
            )
        }

        let payload = MacViseVaultPayload(
            version: 1,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            profiles: entries
        )
        guard let plainData = try? JSONEncoder().encode(payload),
              let sealed = try? AES.GCM.seal(plainData, using: key) else { return nil }

        let env = MacViseVaultEnvelope(
            format: "macvise-vault-v1",
            kdf: "pbkdf2-sha256",
            iterations: iterations,
            salt: salt.base64EncodedString(),
            nonce: Data(sealed.nonce).base64EncodedString(),
            tag: sealed.tag.base64EncodedString(),
            ciphertext: sealed.ciphertext.base64EncodedString()
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(env)
    }

    public func importEncryptedVault(_ data: Data, passphrase: String) -> (added: Int, error: String?) {
        guard let env = try? JSONDecoder().decode(MacViseVaultEnvelope.self, from: data),
              env.format == "macvise-vault-v1",
              let salt = Data(base64Encoded: env.salt),
              let nonceData = Data(base64Encoded: env.nonce),
              let tagData = Data(base64Encoded: env.tag),
              let cipherData = Data(base64Encoded: env.ciphertext) else {
            return (0, "Format de fichier .macvise invalide.")
        }
        guard let key = Self.derivePBKDF2Key(passphrase: passphrase, salt: salt, iterations: max(10_000, env.iterations)) else {
            return (0, "Erreur de dérivation de clé.")
        }
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipherData, tag: tagData)
            let plain = try AES.GCM.open(box, using: key)
            let payload = try JSONDecoder().decode(MacViseVaultPayload.self, from: plain)
            var added = 0
            for item in payload.profiles {
                let proto: ConnectionProtocol
                switch item.protocol.lowercased() {
                case "ftps": proto = .ftps
                case "ftp": proto = .ftp
                default: proto = .sftp
                }
                let auth: AuthMethod
                switch item.authMethod.lowercased() {
                case "publickey": auth = .publicKey
                case "keyboardinteractive": auth = .keyboardInteractive
                default: auth = .password
                }
                if !profiles.contains(where: { $0.host == item.host && $0.port == item.port && $0.username == item.username && $0.effectiveProtocol == proto }) {
                    let p = SSHProfile(
                        name: item.name,
                        host: item.host,
                        port: item.port,
                        username: item.username,
                        authMethod: auth,
                        keyPath: item.keyPath.isEmpty ? "~/.ssh/id_ed25519" : item.keyPath,
                        initialRemoteDir: item.initialRemoteDir.isEmpty ? "/" : item.initialRemoteDir,
                        rememberPassword: !item.password.isEmpty,
                        remoteBookmarks: item.remoteBookmarks.isEmpty ? ["/", "/home", "/var/www"] : item.remoteBookmarks,
                        jumpHost: item.jumpHost,
                        connectionProtocol: proto
                    )
                    saveProfile(p, password: item.password)
                    added += 1
                }
            }
            return (added, nil)
        } catch {
            return (0, "Mot de passe incorrect ou fichier corrompu.")
        }
    }

    // MARK: - Import FileZilla (sitemanager.xml)

    public nonisolated static func parseFileZillaXML(_ xml: String) -> [(profile: SSHProfile, password: String)] {
        var results: [(SSHProfile, String)] = []
        let serverPattern = "<Server>([\\s\\S]*?)</Server>"
        guard let serverRegex = try? NSRegularExpression(pattern: serverPattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsXML = xml as NSString
        let matches = serverRegex.matches(in: xml, range: NSRange(location: 0, length: nsXML.length))

        func extractTag(_ block: String, _ tag: String) -> String {
            let p = "<\(tag)(?:\\s[^>]*)?>([\\s\\S]*?)</\(tag)>"
            guard let r = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = r.firstMatch(in: block, range: NSRange(location: 0, length: (block as NSString).length)),
                  m.numberOfRanges > 1 else { return "" }
            return (block as NSString).substring(with: m.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for m in matches {
            let block = nsXML.substring(with: m.range(at: 1))
            let host = extractTag(block, "Host")
            guard !host.isEmpty else { continue }
            let portStr = extractTag(block, "Port")
            let protoCode = extractTag(block, "Protocol")
            let user = extractTag(block, "User")
            let name = extractTag(block, "Name")
            let remoteDir = extractTag(block, "RemoteDir")

            let proto: ConnectionProtocol
            let defaultPort: Int
            switch protoCode {
            case "1":
                proto = .sftp
                defaultPort = 22
            case "3", "4":
                proto = .ftps
                defaultPort = 21
            default:
                proto = .ftp
                defaultPort = 21
            }
            let port = Int(portStr) ?? defaultPort

            var pass = extractTag(block, "Pass")
            if block.lowercased().contains("encoding=\"base64\""), let decodedData = Data(base64Encoded: pass),
               let decodedStr = String(data: decodedData, encoding: .utf8) {
                pass = decodedStr
            }

            let cleanRemote = remoteDir.hasPrefix("/") ? remoteDir : "/"
            let profile = SSHProfile(
                name: name.isEmpty ? "\(user.isEmpty ? "ftp" : user)@\(host)" : name,
                host: host,
                port: port,
                username: user.isEmpty ? "anonymous" : user,
                authMethod: .password,
                initialRemoteDir: cleanRemote,
                rememberPassword: !pass.isEmpty,
                connectionProtocol: proto
            )
            results.append((profile, pass))
        }
        return results
    }

    @discardableResult
    public func importFromFileZilla(url: URL) -> Int {
        guard let xml = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        let parsed = Self.parseFileZillaXML(xml)
        var added = 0
        for (item, pass) in parsed {
            if !profiles.contains(where: { $0.host == item.host && $0.port == item.port && $0.username == item.username && $0.effectiveProtocol == item.effectiveProtocol }) {
                saveProfile(item, password: pass)
                added += 1
            }
        }
        return added
    }

    // MARK: - Client Key Manager (Génération de clé SSH Ed25519 / RSA 4096)

    public static func generateEd25519Key(named keyName: String) -> (success: Bool, privatePath: String, publicKey: String, message: String) {
        return generateSSHKey(named: keyName, algorithm: "ed25519")
    }

    public static func generateSSHKey(named keyName: String, algorithm: String) -> (success: Bool, privatePath: String, publicKey: String, message: String) {
        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        try? FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sshDir.path)

        let isRSA = algorithm.lowercased() == "rsa"
        let defaultName = isRSA ? "id_rsa_macvise" : "id_ed25519_macvise"
        let safeName = keyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultName : keyName
        let privPath = sshDir.appendingPathComponent(safeName).path
        let pubPath = privPath + ".pub"

        if FileManager.default.fileExists(atPath: privPath) {
            let pub = (try? String(contentsOfFile: pubPath, encoding: .utf8)) ?? ""
            return (true, privPath, pub, "La clé existe déjà : \(privPath)")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        var args = ["-t", isRSA ? "rsa" : "ed25519"]
        if isRSA { args += ["-b", "4096"] }
        args += ["-f", privPath, "-N", "", "-C", "macvise@\(Host.current().localizedName ?? "mac")"]
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                let pub = (try? String(contentsOfFile: pubPath, encoding: .utf8)) ?? ""
                let label = isRSA ? "RSA 4096" : "Ed25519"
                return (true, privPath, pub, "Clé \(label) générée avec succès !")
            } else {
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                return (false, privPath, "", "Erreur ssh-keygen : \(err)")
            }
        } catch {
            return (false, privPath, "", error.localizedDescription)
        }
    }
}
