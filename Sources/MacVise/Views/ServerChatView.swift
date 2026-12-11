import AppKit
import SwiftUI

@MainActor
public final class ServerChatInputState: ObservableObject {
    @Published public var draftText: String = ""
    @Published public var showingCreateRoomSheet: Bool = false
    @Published public var newRoomName: String = ""
    @Published public var newRoomIcon: String = "chevron.left.forwardslash.chevron.right"
    public init() {}
}

/// Forme de bulle style iMessage / Google Messages (coins arrondis + petite queue courbée sur le dernier message d'un groupe)
private struct IMMessageBubbleShape: Shape {
    let isMe: Bool
    let showTail: Bool

    func path(in rect: CGRect) -> Path {
        let r: CGFloat = min(18, min(rect.width, rect.height) / 2)
        let tailWidth: CGFloat = showTail ? 6 : 0
        let bodyRect = isMe
            ? CGRect(x: rect.minX, y: rect.minY, width: rect.width - tailWidth, height: rect.height)
            : CGRect(x: rect.minX + tailWidth, y: rect.minY, width: rect.width - tailWidth, height: rect.height)

        let tl: CGFloat = r
        let tr: CGFloat = r
        let bl: CGFloat = (!isMe && showTail) ? 6 : (!isMe ? 8 : r)
        let br: CGFloat = (isMe && showTail) ? 6 : (isMe ? 8 : r)

        var path = Path()
        path.move(to: CGPoint(x: bodyRect.minX + tl, y: bodyRect.minY))
        path.addLine(to: CGPoint(x: bodyRect.maxX - tr, y: bodyRect.minY))
        path.addArc(center: CGPoint(x: bodyRect.maxX - tr, y: bodyRect.minY + tr), radius: tr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)

        if isMe && showTail {
            // Bord droit + petite queue iMessage en bas à droite
            path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - 12))
            path.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: bodyRect.maxY),
                control: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - 2)
            )
            path.addQuadCurve(
                to: CGPoint(x: bodyRect.maxX - 10, y: bodyRect.maxY),
                control: CGPoint(x: bodyRect.maxX - 2, y: bodyRect.maxY + 1)
            )
        } else {
            path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - br))
            path.addArc(center: CGPoint(x: bodyRect.maxX - br, y: bodyRect.maxY - br), radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        }

        if !isMe && showTail {
            // Bord bas + petite queue iMessage en bas à gauche
            path.addLine(to: CGPoint(x: bodyRect.minX + 10, y: bodyRect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: rect.minX, y: bodyRect.maxY),
                control: CGPoint(x: bodyRect.minX + 2, y: bodyRect.maxY + 1)
            )
            path.addQuadCurve(
                to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - 12),
                control: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - 2)
            )
        } else {
            path.addLine(to: CGPoint(x: bodyRect.minX + bl, y: bodyRect.maxY))
            path.addArc(center: CGPoint(x: bodyRect.minX + bl, y: bodyRect.maxY - bl), radius: bl, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }

        path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + tl))
        path.addArc(center: CGPoint(x: bodyRect.minX + tl, y: bodyRect.minY + tl), radius: tl, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Onglet 💬 Chat d'équipe par serveur avec groupes de discussion (#Général, #Développeurs, + groupes personnalisés)
/// et bulles modernes façon iMessage / Google Messages aux couleurs du thème actif.
public struct ServerChatView: View {
    @ObservedObject var chatManager: ServerChatManager
    @ObservedObject var settings = AppSettings.shared
    @StateObject private var inputState = ServerChatInputState()

    let serverLabel: String
    let currentRemotePath: String
    let onOpenSharedPath: (String) -> Void

    private static let roomIcons: [(icon: String, label: String)] = [
        ("chevron.left.forwardslash.chevron.right", "Dev"),
        ("terminal.fill", "Terminal"),
        ("server.rack", "Infra"),
        ("ladybug.fill", "Bugs"),
        ("paperplane.fill", "Deploy"),
        ("lock.shield.fill", "Sécu"),
        ("person.3.fill", "Équipe"),
        ("bolt.fill", "Urgent")
    ]

    public init(
        chatManager: ServerChatManager,
        serverLabel: String,
        currentRemotePath: String,
        onOpenSharedPath: @escaping (String) -> Void
    ) {
        self.chatManager = chatManager
        self.serverLabel = serverLabel
        self.currentRemotePath = currentRemotePath
        self.onOpenSharedPath = onOpenSharedPath
    }

    private var themeAccent: Color {
        settings.applyThemeToWholeApp ? settings.terminalTheme.accentSwiftUIColor : Color.accentColor
    }

    private var isLightMode: Bool {
        settings.appearance == .light
    }

    /// Choisit automatiquement un texte sombre (#051014 comme sur le site) ou blanc selon la luminosité de l'accent du thème
    private var myBubbleTextColor: Color {
        let ns = NSColor(themeAccent).usingColorSpace(.sRGB) ?? NSColor.systemBlue
        let lum = 0.299 * ns.redComponent + 0.587 * ns.greenComponent + 0.114 * ns.blueComponent
        return lum > 0.36 ? Color(red: 0.02, green: 0.06, blue: 0.08) : Color.white
    }

    private var otherBubbleBg: Color {
        if settings.applyThemeToWholeApp {
            return settings.terminalTheme.chromeTint(isLight: isLightMode)
        }
        return isLightMode ? Color(white: 0.92) : Color(white: 0.19)
    }

    private var chatCanvasBg: Color {
        if settings.applyThemeToWholeApp {
            return isLightMode
                ? Color(NSColor.textBackgroundColor)
                : settings.terminalTheme.chromeTint(isLight: false).opacity(0.45)
        }
        return Color(NSColor.textBackgroundColor)
    }

    public var body: some View {
        HSplitView {
            // MARK: - Barre latérale gauche : Groupes de discussion + Membres en ligne
            VStack(alignment: .leading, spacing: 0) {
                // En-tête Groupes
                HStack {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.caption)
                        .foregroundColor(themeAccent)
                    Text("GROUPES")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        inputState.newRoomName = ""
                        inputState.newRoomIcon = "chevron.left.forwardslash.chevron.right"
                        inputState.showingCreateRoomSheet = true
                    }) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(themeAccent)
                    }
                    .buttonStyle(.plain)
                    .help("Créer un nouveau groupe de discussion (ex: Front, API, Déploiement…)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()

                // Liste des groupes/salons
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(chatManager.rooms) { room in
                            let isSelected = (chatManager.activeRoomId == room.id)
                            let unread = chatManager.unreadByRoom[room.id] ?? 0
                            Button(action: {
                                chatManager.selectRoom(room.id)
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: room.icon)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(isSelected ? myBubbleTextColor : themeAccent)
                                        .frame(width: 18)

                                    Text(room.name)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundColor(isSelected ? myBubbleTextColor : .primary)
                                        .lineLimit(1)

                                    Spacer()

                                    if unread > 0 && !isSelected {
                                        Text("\(unread)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(myBubbleTextColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(themeAccent)
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(isSelected ? themeAccent : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if !room.isDefault {
                                    Button(role: .destructive) {
                                        Task { await chatManager.deleteRoom(room.id) }
                                    } label: {
                                        Label("Supprimer le groupe « \(room.name) »", systemImage: "trash")
                                    }
                                }
                            }
                        }

                        // Bouton discret "+ Nouveau groupe"
                        Button(action: {
                            inputState.newRoomName = ""
                            inputState.newRoomIcon = "chevron.left.forwardslash.chevron.right"
                            inputState.showingCreateRoomSheet = true
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Nouveau groupe…")
                                    .font(.system(size: 11.5, weight: .medium))
                                Spacer()
                            }
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)

                        Divider().padding(.vertical, 8)

                        // Section En ligne
                        HStack(spacing: 6) {
                            Image(systemName: "person.2.fill")
                                .font(.caption2)
                                .foregroundColor(.green)
                            Text("EN LIGNE (\(chatManager.onlinePeers.count))")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)

                        if chatManager.onlinePeers.isEmpty {
                            Text("Connexion au serveur…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        } else {
                            ForEach(chatManager.onlinePeers) { peer in
                                let isMe = (peer.id == chatManager.clientId)
                                HStack(spacing: 8) {
                                    ZStack(alignment: .bottomTrailing) {
                                        avatarCircle(name: peer.name, size: 22)
                                        Circle()
                                            .fill(Color.green)
                                            .frame(width: 7, height: 7)
                                            .overlay(Circle().stroke(Color(NSColor.controlBackgroundColor), lineWidth: 1))
                                    }
                                    Text(isMe ? "\(peer.name) (moi)" : peer.name)
                                        .font(.system(size: 12, weight: isMe ? .semibold : .regular))
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(isMe ? themeAccent.opacity(0.12) : Color.clear)
                                .cornerRadius(7)
                            }
                        }
                    }
                    .padding(8)
                }

                Divider()

                // Pseudo personnalisable directement depuis le chat
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mon pseudo :")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    TextField("Pseudo", text: $settings.chatNickname)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                }
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor))
            }
            .frame(minWidth: 200, idealWidth: 230, maxWidth: 270)

            // MARK: - Zone principale : Fil de discussion style iMessage / Google Messages
            VStack(spacing: 0) {
                // Header du groupe actif
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(themeAccent.opacity(0.16))
                            .frame(width: 32, height: 32)
                        Image(systemName: chatManager.activeRoom.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(themeAccent)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text("# \(chatManager.activeRoom.name)")
                                .font(.system(size: 14, weight: .bold))
                            Text("· \(serverLabel)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Text("Chiffré de bout en bout via tunnel SSH · \(chatManager.onlinePeers.count) connecté(s)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Button(action: {
                        Task { await chatManager.clearHistory() }
                    }) {
                        Label("Vider", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .help("Effacer les messages du groupe « \(chatManager.activeRoom.name) »")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(NSColor.controlBackgroundColor))

                Divider()

                // Fil de messages fidèle au design du site (bulles colorées à droite pour moi, cartes teintées à gauche pour les collègues)
                let roomMsgs = chatManager.activeMessages
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            if roomMsgs.isEmpty {
                                VStack(spacing: 10) {
                                    Spacer().frame(height: 70)
                                    ZStack {
                                        Circle()
                                            .fill(themeAccent.opacity(0.14))
                                            .frame(width: 64, height: 64)
                                        Image(systemName: chatManager.activeRoom.icon)
                                            .font(.system(size: 28))
                                            .foregroundColor(themeAccent)
                                    }
                                    Text("Bienvenue dans # \(chatManager.activeRoom.name)")
                                        .font(.headline)
                                    Text("Aucun message pour l'instant. Lance la discussion ci-dessous : toute l'équipe connectée sur \(serverLabel) recevra tes bulles en direct !")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: 360)
                                }
                                .frame(maxWidth: .infinity)
                            } else {
                                ForEach(Array(roomMsgs.enumerated()), id: \.element.id) { idx, msg in
                                    let prev = idx > 0 ? roomMsgs[idx - 1] : nil
                                    let showDaySeparator = (prev == nil || prev!.dayKey != msg.dayKey)
                                    let isMe = chatManager.isMyMessage(msg)

                                    VStack(spacing: 10) {
                                        if showDaySeparator {
                                            Text(msg.formattedDayLabel)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(.secondary)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 4)
                                                .background(themeAccent.opacity(0.12))
                                                .clipShape(Capsule())
                                                .padding(.top, idx == 0 ? 2 : 8)
                                        }

                                        HStack(alignment: .bottom, spacing: 0) {
                                            if isMe { Spacer(minLength: 80) }

                                            VStack(alignment: .leading, spacing: 6) {
                                                // En-tête dans la bulle exactement comme sur le site : "Moi (Kevin) · 23:46" ou "Jordan · 23:45"
                                                HStack(spacing: 5) {
                                                    Text(isMe ? "Moi (\(msg.senderName))" : msg.senderName)
                                                        .font(.system(size: 11.5, weight: .bold))
                                                    Text("· \(msg.formattedTime)")
                                                        .font(.system(size: 11, weight: .medium))
                                                }
                                                .foregroundColor(isMe ? myBubbleTextColor.opacity(0.78) : Color.secondary)

                                                Text(msg.text)
                                                    .font(.system(size: 13.5))
                                                    .lineSpacing(2)
                                                    .textSelection(.enabled)
                                                    .foregroundColor(isMe ? myBubbleTextColor : .primary)

                                                if let path = msg.sharedPath, !path.isEmpty {
                                                    Button(action: { onOpenSharedPath(path) }) {
                                                        HStack(spacing: 6) {
                                                            Image(systemName: "folder.fill")
                                                                .font(.system(size: 11.5))
                                                            Text("Ouvrir \(path)")
                                                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                                                .lineLimit(1)
                                                        }
                                                        .padding(.horizontal, 10)
                                                        .padding(.vertical, 6)
                                                        .background(
                                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                                .fill(isMe ? Color.black.opacity(0.16) : themeAccent.opacity(0.20))
                                                        )
                                                        .foregroundColor(isMe ? myBubbleTextColor : themeAccent)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .padding(.top, 2)
                                                }
                                            }
                                            .padding(.horizontal, 16)
                                            .padding(.vertical, 12)
                                            .background(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .fill(isMe ? themeAccent : otherBubbleBg)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .stroke(isMe ? Color.clear : themeAccent.opacity(0.30), lineWidth: 1)
                                            )
                                            .shadow(
                                                color: isMe ? themeAccent.opacity(0.28) : Color.black.opacity(0.16),
                                                radius: isMe ? 8 : 4,
                                                y: 2
                                            )

                                            if !isMe { Spacer(minLength: 80) }
                                        }
                                    }
                                    .id(msg.id)
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .background(
                        ZStack {
                            Color(NSColor.textBackgroundColor)
                            chatCanvasBg
                        }
                    )
                    .onChange(of: roomMsgs.count) { _ in
                        if let last = roomMsgs.last {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: chatManager.activeRoomId) { _ in
                        if let last = chatManager.activeMessages.last {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }

                if let err = chatManager.lastError {
                    Text("⚠️ \(err)")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                }

                Divider()

                // MARK: - Barre d'envoi façon iMessage / Google Messages (pilule arrondie + bouton rond flèche)
                HStack(spacing: 10) {
                    Button(action: {
                        let pathToShare = currentRemotePath
                        let text = inputState.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                        inputState.draftText = ""
                        Task {
                            await chatManager.sendMessage(
                                text.isEmpty ? "Regarde ce dossier sur le serveur :" : text,
                                sharedPath: pathToShare
                            )
                        }
                    }) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 15))
                            .foregroundColor(themeAccent)
                            .frame(width: 32, height: 32)
                            .background(themeAccent.opacity(0.14))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Partager mon dossier SFTP courant (\(currentRemotePath)) dans # \(chatManager.activeRoom.name)")

                    HStack(spacing: 8) {
                        TextField("Message dans # \(chatManager.activeRoom.name)…", text: $inputState.draftText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13.5))
                            .onSubmit {
                                sendCurrentDraft()
                            }

                        Button(action: sendCurrentDraft) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(myBubbleTextColor)
                                .frame(width: 26, height: 26)
                                .background(
                                    inputState.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? themeAccent.opacity(0.35)
                                        : themeAccent
                                )
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(chatManager.isSending)
                        .help("Envoyer le message (Entrée)")
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 5)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color(NSColor.textBackgroundColor))
                    )
                    .overlay(
                        Capsule()
                            .stroke(themeAccent.opacity(0.32), lineWidth: 1)
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(NSColor.controlBackgroundColor))
            }
        }
        .sheet(isPresented: $inputState.showingCreateRoomSheet) {
            createRoomSheet
        }
        .onAppear {
            chatManager.isChatTabActive = true
        }
        .onDisappear {
            chatManager.isChatTabActive = false
        }
    }

    // MARK: - Sheet de création d'un groupe de discussion
    private var createRoomSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: inputState.newRoomIcon)
                    .font(.title2)
                    .foregroundColor(themeAccent)
                    .frame(width: 36, height: 36)
                    .background(themeAccent.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Créer un groupe de discussion")
                        .font(.headline)
                    Text("Partagé instantanément avec toute l'équipe sur \(serverLabel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Nom du groupe :")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("ex : Backend, Déploiement, Bugs, API…", text: $inputState.newRoomName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { createRoomAction() }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Icône du groupe :")
                    .font(.caption)
                    .foregroundColor(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74))], spacing: 8) {
                    ForEach(Self.roomIcons, id: \.icon) { item in
                        let selected = (inputState.newRoomIcon == item.icon)
                        Button(action: { inputState.newRoomIcon = item.icon }) {
                            VStack(spacing: 4) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 16))
                                Text(item.label)
                                    .font(.caption2)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundColor(selected ? myBubbleTextColor : .primary)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? themeAccent : Color(NSColor.controlBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(selected ? themeAccent : Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Annuler") {
                    inputState.showingCreateRoomSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Créer le groupe") {
                    createRoomAction()
                }
                .buttonStyle(.borderedProminent)
                .disabled(inputState.newRoomName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private func createRoomAction() {
        let name = inputState.newRoomName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let icon = inputState.newRoomIcon
        inputState.showingCreateRoomSheet = false
        Task {
            _ = await chatManager.createRoom(name: name, icon: icon)
        }
    }

    private func sendCurrentDraft() {
        let text = inputState.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        inputState.draftText = ""
        Task {
            await chatManager.sendMessage(text)
        }
    }

    private func avatarCircle(name: String, size: CGFloat) -> some View {
        let color = avatarColor(for: name)
        return Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.44, weight: .bold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [color.opacity(0.85), color],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(Circle())
    }

    private func avatarColor(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.16, green: 0.56, blue: 0.96),
            Color(red: 0.18, green: 0.72, blue: 0.52),
            Color(red: 0.58, green: 0.36, blue: 0.94),
            Color(red: 0.94, green: 0.46, blue: 0.22),
            Color(red: 0.88, green: 0.28, blue: 0.56),
            Color(red: 0.12, green: 0.68, blue: 0.78)
        ]
        var hash = 0
        for u in name.lowercased().unicodeScalars {
            hash = (hash &* 31) &+ Int(u.value)
        }
        return palette[abs(hash) % palette.count]
    }
}
