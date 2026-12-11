import Foundation

public enum ConnectionProtocol: String, Codable, CaseIterable, Sendable {
    case sftp = "SSH / SFTP"
    case ftps = "FTPS (TLS)"
    case ftp = "FTP"
}

public enum AuthMethod: String, Codable, CaseIterable, Sendable {
    case password = "Mot de passe"
    case publicKey = "Clé Publique"
    case keyboardInteractive = "Interactif"
}

public enum TunnelDirection: String, Codable, CaseIterable, Sendable {
    case c2s = "C2S (Local → Serveur)"
    case s2c = "S2C (Serveur → Local)"
}

public struct PortForwardRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var direction: TunnelDirection
    public var listenHost: String
    public var listenPort: Int
    public var targetHost: String
    public var targetPort: Int
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String = "Nouveau tunnel",
        direction: TunnelDirection = .c2s,
        listenHost: String = "127.0.0.1",
        listenPort: Int = 8080,
        targetHost: String = "127.0.0.1",
        targetPort: Int = 80,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.direction = direction
        self.listenHost = listenHost
        self.listenPort = listenPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.isEnabled = isEnabled
    }
}

public struct SSHProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: AuthMethod
    public var keyPath: String
    public var initialRemoteDir: String
    public var initialLocalDir: String
    public var rememberPassword: Bool
    public var socksEnabled: Bool
    public var socksPort: Int
    public var portForwards: [PortForwardRule]
    public var remoteBookmarks: [String]
    public var jumpHost: String
    public var autoReconnect: Bool
    public var enableAgentForwarding: Bool
    public var tagColor: String
    public var connectionProtocol: ConnectionProtocol?

    public var effectiveProtocol: ConnectionProtocol {
        connectionProtocol ?? .sftp
    }

    public var isFTP: Bool {
        effectiveProtocol == .ftp || effectiveProtocol == .ftps
    }

    public init(
        id: UUID = UUID(),
        name: String = "Mon Serveur",
        host: String = "127.0.0.1",
        port: Int = 22,
        username: String = "root",
        authMethod: AuthMethod = .password,
        keyPath: String = "~/.ssh/id_ed25519",
        initialRemoteDir: String = "/",
        initialLocalDir: String = FileManager.default.homeDirectoryForCurrentUser.path,
        rememberPassword: Bool = true,
        socksEnabled: Bool = false,
        socksPort: Int = 1080,
        portForwards: [PortForwardRule] = [],
        remoteBookmarks: [String] = ["/", "/root", "/home", "/etc", "/var/log"],
        jumpHost: String = "",
        autoReconnect: Bool = true,
        enableAgentForwarding: Bool = false,
        tagColor: String = "blue",
        connectionProtocol: ConnectionProtocol = .sftp
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.keyPath = keyPath
        self.initialRemoteDir = initialRemoteDir
        self.initialLocalDir = initialLocalDir
        self.rememberPassword = rememberPassword
        self.socksEnabled = socksEnabled
        self.socksPort = socksPort
        self.portForwards = portForwards
        self.remoteBookmarks = remoteBookmarks
        self.jumpHost = jumpHost
        self.autoReconnect = autoReconnect
        self.enableAgentForwarding = enableAgentForwarding
        self.tagColor = tagColor
        self.connectionProtocol = connectionProtocol
    }

    // Décodage rétro-compatible si d'anciens profils n'ont pas les nouveaux champs
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Mon Serveur"
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? "root"
        authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .password
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? "~/.ssh/id_ed25519"
        initialRemoteDir = try c.decodeIfPresent(String.self, forKey: .initialRemoteDir) ?? "/"
        initialLocalDir = try c.decodeIfPresent(String.self, forKey: .initialLocalDir) ?? FileManager.default.homeDirectoryForCurrentUser.path
        rememberPassword = try c.decodeIfPresent(Bool.self, forKey: .rememberPassword) ?? true
        socksEnabled = try c.decodeIfPresent(Bool.self, forKey: .socksEnabled) ?? false
        socksPort = try c.decodeIfPresent(Int.self, forKey: .socksPort) ?? 1080
        portForwards = try c.decodeIfPresent([PortForwardRule].self, forKey: .portForwards) ?? []
        remoteBookmarks = try c.decodeIfPresent([String].self, forKey: .remoteBookmarks) ?? ["/", "/root", "/home", "/etc", "/var/log"]
        jumpHost = try c.decodeIfPresent(String.self, forKey: .jumpHost) ?? ""
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        enableAgentForwarding = try c.decodeIfPresent(Bool.self, forKey: .enableAgentForwarding) ?? false
        tagColor = try c.decodeIfPresent(String.self, forKey: .tagColor) ?? "blue"
        connectionProtocol = try c.decodeIfPresent(ConnectionProtocol.self, forKey: .connectionProtocol) ?? .sftp
    }
}
