import AppKit
import Foundation

public struct ChatRoom: Identifiable, Codable, Equatable, Sendable {
    public let id: String          // Slug sécurisé ex: "general", "dev", "deploiement"
    public let name: String        // Nom affiché ex: "Général", "Développeurs"
    public let icon: String        // SF Symbol
    public let createdBy: String
    public let isDefault: Bool

    public init(id: String, name: String, icon: String = "number", createdBy: String = "système", isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdBy = createdBy
        self.isDefault = isDefault
    }

    public static let defaultRooms: [ChatRoom] = [
        ChatRoom(id: "general", name: "Général", icon: "bubble.left.and.bubble.right.fill", createdBy: "système", isDefault: true),
        ChatRoom(id: "dev", name: "Développeurs", icon: "chevron.left.forwardslash.chevron.right", createdBy: "système", isDefault: true)
    ]
}

public struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let senderId: String
    public let senderName: String
    public let text: String
    public let timestamp: Double
    public let sharedPath: String?
    public let room: String?

    public init(
        id: String = UUID().uuidString,
        senderId: String,
        senderName: String,
        text: String,
        timestamp: Double = Date().timeIntervalSince1970,
        sharedPath: String? = nil,
        room: String? = "general"
    ) {
        self.id = id
        self.senderId = senderId
        self.senderName = senderName
        self.text = text
        self.timestamp = timestamp
        self.sharedPath = sharedPath
        self.room = room
    }

    /// Rétrocompatibilité : les anciens messages sans champ `room` appartiennent à "general"
    public var effectiveRoom: String {
        guard let r = room, !r.isEmpty else { return "general" }
        return r
    }

    public var formattedTime: String {
        let d = Date(timeIntervalSince1970: timestamp)
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    public var dayKey: String {
        let d = Date(timeIntervalSince1970: timestamp)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    public var formattedDayLabel: String {
        let d = Date(timeIntervalSince1970: timestamp)
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Aujourd'hui" }
        if cal.isDateInYesterday(d) { return "Hier" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEEE d MMMM"
        return f.string(from: d).capitalized
    }
}

public struct OnlinePeer: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let lastSeen: Double
}

/// Chat temps réel 100 % privé et chiffré par SSH entre tous les utilisateurs MacVise connectés sur le même serveur.
/// Supporte plusieurs groupes/salons (#Général, #Développeurs, + groupes personnalisés) sans rien installer côté serveur.
@MainActor
public final class ServerChatManager: ObservableObject {
    @Published public var messages: [ChatMessage] = []
    @Published public var rooms: [ChatRoom] = ChatRoom.defaultRooms
    @Published public var activeRoomId: String = "general"
    @Published public var onlinePeers: [OnlinePeer] = []
    @Published public var unreadByRoom: [String: Int] = [:]
    @Published public var unreadCount: Int = 0
    @Published public var isChatTabActive: Bool = false {
        didSet {
            if isChatTabActive {
                unreadByRoom[activeRoomId] = 0
                recomputeTotalUnread()
            }
        }
    }
    @Published public var isSending: Bool = false
    @Published public var lastError: String? = nil

    public let clientId: String = {
        let key = "macvise.chat.stableClientId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let fresh = String(UUID().uuidString.prefix(12))
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }()

    /// Identifie mes propres messages même après un redémarrage de l'app ou une mise à jour
    public func isMyMessage(_ msg: ChatMessage) -> Bool {
        if msg.senderId == clientId { return true }
        let myNick = currentNickname().trimmingCharacters(in: .whitespacesAndNewlines)
        let msgNick = msg.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !myNick.isEmpty && msgNick.caseInsensitiveCompare(myNick) == .orderedSame
    }

    private weak var remoteFS: RealRemoteFileSystem?
    private var pollTask: Task<Void, Never>? = nil
    private var knownMessageIds: Set<String> = []
    private var hasCompletedInitialLoad: Bool = false

    private static let msgsDir = "/tmp/.macvise_chat_msgs"
    private static let roomsDir = "/tmp/.macvise_chat_rooms"
    private static let presenceDir = "/tmp/.macvise_presence"

    public init() {}

    public var activeRoom: ChatRoom {
        rooms.first(where: { $0.id == activeRoomId }) ?? ChatRoom.defaultRooms[0]
    }

    public var activeMessages: [ChatMessage] {
        messages.filter { $0.effectiveRoom == activeRoomId }
    }

    public func selectRoom(_ roomId: String) {
        activeRoomId = roomId
        unreadByRoom[roomId] = 0
        recomputeTotalUnread()
    }

    private func recomputeTotalUnread() {
        unreadCount = unreadByRoom.values.reduce(0, +)
    }

    public func start(remoteFS: RealRemoteFileSystem) {
        stop()
        self.remoteFS = remoteFS
        self.messages = []
        self.rooms = ChatRoom.defaultRooms
        self.activeRoomId = "general"
        self.onlinePeers = []
        self.unreadByRoom = [:]
        self.unreadCount = 0
        self.knownMessageIds = []
        self.hasCompletedInitialLoad = false

        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                await self.syncOnce()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    public func stop() {
        let fs = remoteFS
        let cid = clientId
        pollTask?.cancel()
        pollTask = nil
        remoteFS = nil
        messages = []
        rooms = ChatRoom.defaultRooms
        activeRoomId = "general"
        onlinePeers = []
        unreadByRoom = [:]
        unreadCount = 0
        knownMessageIds = []
        hasCompletedInitialLoad = false

        if let fs = fs, fs.isConnected {
            Task {
                _ = await fs.runRawSSHCommand("rm -f \(Self.presenceDir)/\(cid).txt 2>/dev/null || true")
            }
        }
    }

    /// Crée un nouveau groupe/salon de discussion partagé sur le serveur
    public func createRoom(name: String, icon: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let slug = Self.slugifyRoomName(trimmed)
        guard !slug.isEmpty else {
            lastError = "Nom de groupe invalide (utilise des lettres ou chiffres)."
            return false
        }
        if rooms.contains(where: { $0.id == slug }) {
            selectRoom(slug)
            return true
        }
        guard let fs = remoteFS, fs.isConnected else { return false }

        let safeIcon = Self.sanitizeIconName(icon)
        let room = ChatRoom(
            id: slug,
            name: String(trimmed.prefix(28)),
            icon: safeIcon,
            createdBy: currentNickname(),
            isDefault: false
        )
        guard let encoded = try? JSONEncoder().encode(room) else { return false }
        let b64 = encoded.base64EncodedString()
        let roomFile = "\(Self.roomsDir)/\(slug).room"

        let cmd = """
        mkdir -p \(Self.roomsDir) 2>/dev/null; \
        chmod 1777 \(Self.roomsDir) 2>/dev/null || true; \
        printf '%s\\n' '\(b64)' > '\(roomFile)' && chmod 644 '\(roomFile)' 2>/dev/null || true
        """
        let (_, code, err) = await fs.runRawSSHCommand(cmd)
        if code == 0 {
            rooms.append(room)
            selectRoom(slug)
            lastError = nil
            return true
        } else {
            lastError = err.isEmpty ? "Impossible de créer le groupe (code \(code))." : err
            return false
        }
    }

    /// Supprime un groupe personnalisé (les groupes par défaut Général / Développeurs sont protégés)
    public func deleteRoom(_ roomId: String) async {
        guard let target = rooms.first(where: { $0.id == roomId }), !target.isDefault else { return }
        guard let fs = remoteFS, fs.isConnected else { return }

        let slug = Self.slugifyRoomName(roomId)
        guard !slug.isEmpty else { return }

        _ = await fs.runRawSSHCommand("rm -f '\(Self.roomsDir)/\(slug).room' 2>/dev/null || true")
        rooms.removeAll { $0.id == roomId }
        unreadByRoom[roomId] = nil
        if activeRoomId == roomId {
            activeRoomId = "general"
        }
        recomputeTotalUnread()
    }

    public func sendMessage(_ rawText: String, sharedPath: String? = nil) async {
        let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty || sharedPath != nil else { return }
        guard let fs = remoteFS, fs.isConnected else { return }

        isSending = true
        lastError = nil
        defer { isSending = false }

        let nick = currentNickname()
        let msg = ChatMessage(
            senderId: clientId,
            senderName: nick,
            text: clean.isEmpty ? "Dossier partagé :" : clean,
            sharedPath: sharedPath,
            room: activeRoomId
        )

        guard let encoded = try? JSONEncoder().encode(msg),
              let b64 = Optional(encoded.base64EncodedString()) else { return }

        // 1 fichier par message dans /tmp/.macvise_chat_msgs -> contourne fs.protected_regular sur Ubuntu/Debian multi-utilisateurs !
        let stamp = Int64(msg.timestamp * 1000)
        let msgFile = "\(Self.msgsDir)/\(stamp)_\(clientId)_\(String(msg.id.prefix(6))).msg"
        let cmd = """
        mkdir -p \(Self.presenceDir) \(Self.msgsDir) \(Self.roomsDir) 2>/dev/null; \
        chmod 1777 \(Self.presenceDir) \(Self.msgsDir) \(Self.roomsDir) 2>/dev/null || true; \
        printf '%s\\n' '\(b64)' > '\(msgFile)' && chmod 644 '\(msgFile)' 2>/dev/null || true
        """
        let (_, code, err) = await fs.runRawSSHCommand(cmd)
        if code == 0 {
            knownMessageIds.insert(msg.id)
            messages.append(msg)
        } else {
            lastError = err.isEmpty ? "Impossible d'envoyer le message (code \(code))." : err
        }
    }

    public func clearHistory() async {
        guard let fs = remoteFS, fs.isConnected else { return }
        let roomToClear = activeRoomId
        // C3 : valider strictement que chaque ID est un UUID valide avant toute commande shell et quoter chaque chemin
        let validIds = Set(messages.filter { $0.effectiveRoom == roomToClear && UUID(uuidString: $0.id) != nil }.map { $0.id })
        if roomToClear == "general" && rooms.count <= 2 && messages.allSatisfy({ $0.effectiveRoom == "general" }) {
            _ = await fs.runRawSSHCommand("rm -f '\(Self.msgsDir)'/*.msg 2>/dev/null || true")
        } else {
            let safePrefixes = validIds.compactMap { id -> String? in
                let p = String(id.prefix(6))
                let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF-")
                guard p.count == 6, p.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
                return p
            }
            if !safePrefixes.isEmpty {
                let rmCmds = safePrefixes.map { "rm -f '\(Self.msgsDir)'/*_'\($0)'.msg 2>/dev/null || true" }.joined(separator: "; ")
                _ = await fs.runRawSSHCommand(rmCmds)
            }
        }
        messages.removeAll { $0.effectiveRoom == roomToClear }
        knownMessageIds.subtract(validIds)
        unreadByRoom[roomToClear] = 0
        recomputeTotalUnread()
    }

    private func currentNickname() -> String {
        let n = AppSettings.shared.chatNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? NSUserName() : n
    }

    private func syncOnce() async {
        guard let fs = remoteFS, fs.isConnected else { return }

        let nickB64 = Data(currentNickname().utf8).base64EncodedString()
        let cid = clientId

        let cmd = """
        mkdir -p \(Self.presenceDir) \(Self.msgsDir) \(Self.roomsDir) 2>/dev/null; \
        chmod 1777 \(Self.presenceDir) \(Self.msgsDir) \(Self.roomsDir) 2>/dev/null || true; \
        now=$(date +%s); \
        printf '%s|%s|%s\\n' "\(cid)" "$now" "\(nickB64)" > \(Self.presenceDir)/\(cid).txt 2>/dev/null; \
        chmod 644 \(Self.presenceDir)/\(cid).txt 2>/dev/null || true; \
        echo "===ROOMS==="; \
        for f in \(Self.roomsDir)/*.room; do [ -f "$f" ] && cat "$f"; done 2>/dev/null; \
        echo "===PEERS==="; \
        for f in \(Self.presenceDir)/*.txt; do [ -f "$f" ] && cat "$f"; done 2>/dev/null; \
        echo "===MSGS==="; \
        ls -1 \(Self.msgsDir)/*.msg 2>/dev/null | sort | tail -n 200 | while read -r mf; do [ -f "$mf" ] && cat "$mf"; done 2>/dev/null || true
        """

        let (out, code, _) = await fs.runRawSSHCommand(cmd)
        guard code == 0 else { return }

        let (parsedRooms, parsedPeers, parsedMsgs) = Self.parseSyncOutput(out, nowEpoch: Date().timeIntervalSince1970)
        if parsedRooms != self.rooms {
            self.rooms = parsedRooms
            if !parsedRooms.contains(where: { $0.id == self.activeRoomId }) {
                self.activeRoomId = "general"
            }
        }
        self.onlinePeers = parsedPeers

        var newFromOthersCount = 0
        for m in parsedMsgs {
            if !knownMessageIds.contains(m.id) {
                knownMessageIds.insert(m.id)
                if hasCompletedInitialLoad && m.senderId != clientId {
                    newFromOthersCount += 1
                    let r = m.effectiveRoom
                    if !isChatTabActive || r != activeRoomId {
                        unreadByRoom[r, default: 0] += 1
                    }
                }
            }
        }

        if parsedMsgs != self.messages {
            self.messages = parsedMsgs
        }

        if newFromOthersCount > 0 {
            recomputeTotalUnread()
            NSSound(named: NSSound.Name("Tink"))?.play()
        }
        hasCompletedInitialLoad = true
    }

    // MARK: - Helpers sécurisés & Parsing

    public nonisolated static func slugifyRoomName(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        var out = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if scalar == " " || scalar == "." || scalar == "/" {
                if !out.isEmpty && !lastWasDash {
                    out.append("-")
                    lastWasDash = true
                }
            }
        }
        while out.hasSuffix("-") || out.hasSuffix("_") { out.removeLast() }
        while out.hasPrefix("-") || out.hasPrefix("_") { out.removeFirst() }
        return String(out.prefix(24))
    }

    private nonisolated static func sanitizeIconName(_ icon: String) -> String {
        let allowed = Set([
            "chevron.left.forwardslash.chevron.right",
            "terminal.fill",
            "server.rack",
            "ladybug.fill",
            "paperplane.fill",
            "lock.shield.fill",
            "person.3.fill",
            "bolt.fill",
            "wrench.and.screwdriver.fill",
            "number"
        ])
        return allowed.contains(icon) ? icon : "number"
    }

    public nonisolated static func parseSyncOutput(_ raw: String, nowEpoch: Double) -> ([ChatRoom], [OnlinePeer], [ChatMessage]) {
        var customRooms: [ChatRoom] = []
        var peers: [OnlinePeer] = []
        var msgs: [ChatMessage] = []

        enum Section { case none, rooms, peers, msgs }
        var section: Section = .none

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.replacingOccurrences(of: "\r", with: "").trimmingCharacters(in: .whitespaces)
            if line == "===ROOMS===" { section = .rooms; continue }
            if line == "===PEERS===" { section = .peers; continue }
            if line == "===MSGS===" { section = .msgs; continue }
            if line.isEmpty { continue }

            switch section {
            case .rooms:
                if let data = Data(base64Encoded: line),
                   let room = try? JSONDecoder().decode(ChatRoom.self, from: data),
                   !ChatRoom.defaultRooms.contains(where: { $0.id == room.id }) {
                    customRooms.append(room)
                }
            case .peers:
                let parts = line.split(separator: "|", maxSplits: 2).map(String.init)
                if parts.count == 3, let ts = Double(parts[1]), abs(nowEpoch - ts) <= 30 {
                    let nameData = Data(base64Encoded: parts[2])
                    let name = nameData.flatMap { String(data: $0, encoding: .utf8) } ?? parts[2]
                    peers.append(OnlinePeer(id: parts[0], name: name, lastSeen: ts))
                }
            case .msgs:
                if let data = Data(base64Encoded: line),
                   let msg = try? JSONDecoder().decode(ChatMessage.self, from: data) {
                    msgs.append(msg)
                }
            case .none:
                break
            }
        }

        customRooms.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let allRooms = ChatRoom.defaultRooms + customRooms
        peers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (allRooms, peers, msgs)
    }
}
