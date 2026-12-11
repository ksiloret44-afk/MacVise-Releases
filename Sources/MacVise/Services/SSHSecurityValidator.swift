import Foundation

/// Validations strictes de sécurité SSH et réseau (anti-injection d'options OpenSSH, HTTPS GitHub, permissions POSIX)
public enum SSHSecurityValidator {
    // Protège contre l'injection d'options OpenSSH, shell ET caractères de contrôle (CVE-2025-61984)
    private static let forbiddenShellChars = CharacterSet(charactersIn: " \t\r\n;|&`$()<>\"'\\").union(.controlCharacters)

    /// Protège contre le Path Traversal SFTP/SCP (CVE-2026-59995 / CVE-2026-59996)
    public static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    /// Refuse tout hôte vide, commençant par '-' (injection d'option OpenSSH -oProxyCommand=...) ou contenant des caractères shell
    public static func isValidHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, host.count <= 255 else { return false }
        guard !host.hasPrefix("-") else { return false }
        return host.rangeOfCharacter(from: forbiddenShellChars) == nil
    }

    public static func isValidUsername(_ raw: String) -> Bool {
        let user = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, user.count <= 128 else { return false }
        guard !user.hasPrefix("-") else { return false }
        return user.rangeOfCharacter(from: forbiddenShellChars) == nil
    }

    public static func isValidJumpHost(_ raw: String) -> Bool {
        let jump = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if jump.isEmpty { return true }
        guard jump.count <= 512, !jump.hasPrefix("-") else { return false }
        return jump.rangeOfCharacter(from: forbiddenShellChars) == nil
    }

    public static func isValidPort(_ port: Int) -> Bool {
        return (1...65535).contains(port)
    }

    /// Vérifie qu'un profil SSH complet est sain avant d'invoquer OpenSSH
    public static func validateProfile(_ profile: SSHProfile) -> String? {
        if !isValidHost(profile.host) {
            return "Nom d'hôte invalide ou dangereux : '\(profile.host)'"
        }
        if !isValidUsername(profile.username) {
            return "Nom d'utilisateur invalide : '\(profile.username)'"
        }
        if !isValidPort(profile.port) {
            return "Port SSH invalide : \(profile.port) (doit être entre 1 et 65535)"
        }
        if !isValidJumpHost(profile.jumpHost) {
            return "Serveur rebond (ProxyJump) invalide : '\(profile.jumpHost)'"
        }
        return nil
    }

    /// Exige HTTPS strict sur un domaine officiel GitHub pour l'Auto-Updater
    public static func isTrustedUpdateURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        let allowedExact: Set<String> = [
            "github.com",
            "api.github.com",
            "objects.githubusercontent.com",
            "release-assets.githubusercontent.com"
        ]
        if allowedExact.contains(host) { return true }
        return host.hasSuffix(".githubusercontent.com") || host.hasSuffix(".github.com")
    }

    /// Force des permissions POSIX privées (700 sur dossier, 600 sur fichier)
    public static func restrictPermissions(path: String, isDirectory: Bool) {
        let mode: Int = isDirectory ? 0o700 : 0o600
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
    }
}
