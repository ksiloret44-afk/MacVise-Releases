import AppKit
import SwiftUI

public struct TerminalTab: Identifiable {
    public let id: UUID
    public var title: String
    public let session: SSHTerminalSession

    public init(id: UUID = UUID(), title: String, session: SSHTerminalSession) {
        self.id = id
        self.title = title
        self.session = session
    }
}

@MainActor
public final class MultiTerminalManager: ObservableObject {
    @Published public var tabs: [TerminalTab] = []
    @Published public var selectedTabId: UUID? = nil
    @Published public var fontSize: CGFloat = 13
    @Published public var theme: TerminalTheme = .obsidian
    @Published public var searchQuery: String = ""
    @Published public var showSnippetsSidebar: Bool = true
    @Published public var showServerHUD: Bool = true
    @Published public var telemetry: ServerTelemetry? = nil
    @Published public var showingSnippetsManager: Bool = false
    @Published public var newSnippetName: String = ""
    @Published public var newSnippetCommand: String = ""

    public weak var remoteFS: RealRemoteFileSystem? = nil
    private var hudTimer: Timer? = nil

    private var currentProfile: SSHProfile?
    private var currentPassword: String?
    private var currentOtpCode: String?
    private var counter: Int = 0

    public init() {}

    public var activeSession: SSHTerminalSession? {
        if let id = selectedTabId, let found = tabs.first(where: { $0.id == id }) {
            return found.session
        }
        return tabs.first?.session
    }

    public func startInitialSession(profile: SSHProfile, password: String?, otpCode: String? = nil) {
        stopAll()
        self.currentProfile = profile
        self.currentPassword = password
        self.currentOtpCode = otpCode
        self.counter = 0
        addTab()
        startHUDPolling()
    }

    public func startHUDPolling() {
        hudTimer?.invalidate()
        refreshTelemetry()
        hudTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTelemetry()
            }
        }
    }

    public func refreshTelemetry() {
        guard showServerHUD, let rfs = remoteFS, rfs.isConnected else { return }
        Task {
            let stats = await rfs.fetchServerTelemetry()
            await MainActor.run {
                self.telemetry = stats
            }
        }
    }

    public func addTab() {
        guard let p = currentProfile else { return }
        counter += 1
        let session = SSHTerminalSession()
        session.start(profile: p, password: currentPassword, otpCode: currentOtpCode)
        let tab = TerminalTab(title: "Terminal \(counter)", session: session)
        tabs.append(tab)
        selectedTabId = tab.id
    }

    public func closeTab(id: UUID) {
        if let idx = tabs.firstIndex(where: { $0.id == id }) {
            tabs[idx].session.stop()
            tabs.remove(at: idx)
            if selectedTabId == id {
                selectedTabId = tabs.last?.id
            }
        }
    }

    public func openDirectory(_ remotePath: String) {
        if activeSession == nil {
            addTab()
        }
        let escaped = remotePath.replacingOccurrences(of: "'", with: "'\\''")
        activeSession?.sendString("cd '\(escaped)' && ls\r")
    }

    public func exportActiveLog() {
        guard let active = activeSession else { return }
        let content = active.emulator.exportFullText()
        let panel = NSSavePanel()
        panel.title = "Enregistrer le journal du terminal SSH"
        panel.nameFieldStringValue = "macvise_terminal_log.txt"
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    public func stopAll() {
        hudTimer?.invalidate()
        hudTimer = nil
        telemetry = nil
        for tab in tabs {
            tab.session.stop()
        }
        tabs.removeAll()
        selectedTabId = nil
    }
}

public struct MultiTerminalView: View {
    @ObservedObject var manager: MultiTerminalManager
    @ObservedObject private var settings = AppSettings.shared

    public init(manager: MultiTerminalManager) {
        self.manager = manager
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Barre d'onglets multi-terminaux + Thème + Recherche + Zoom + Export Log
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(manager.tabs) { tab in
                            let isSelected = (tab.id == manager.selectedTabId)
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(tab.session.isRunning ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(tab.title)
                                    .font(.caption)
                                    .fontWeight(isSelected ? .semibold : .regular)
                                if manager.tabs.count > 1 {
                                    Button(action: { manager.closeTab(id: tab.id) }) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSelected ? Color.accentColor.opacity(0.25) : Color(NSColor.textBackgroundColor).opacity(0.5))
                            .cornerRadius(5)
                            .onTapGesture {
                                manager.selectedTabId = tab.id
                            }
                        }

                        Button(action: { manager.addTab() }) {
                            Label("Nouveau", systemImage: "plus")
                                .font(.caption)
                        }
                        .controlSize(.small)
                        .help("Ouvrir un nouvel onglet de terminal SSH (Cmd+T)")
                    }
                }

                Spacer()

                // Recherche dans le terminal
                HStack(spacing: 4) {
                    TextField("Rechercher...", text: $manager.searchQuery)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.caption)
                        .frame(width: 110)
                    if !manager.searchQuery.isEmpty, let active = manager.activeSession {
                        let hits = active.emulator.searchMatchCount(query: manager.searchQuery)
                        Text("\(hits)")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(hits > 0 ? Color.yellow.opacity(0.3) : Color.secondary.opacity(0.2))
                            .cornerRadius(4)
                    }
                }

                // Bouton afficher/masquer le HUD Serveur temps réel (CPU / RAM / Disque)
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        manager.showServerHUD.toggle()
                        if manager.showServerHUD { manager.refreshTelemetry() }
                    }
                }) {
                    Label("HUD", systemImage: manager.showServerHUD ? "gauge.with.dots.needle.67percent" : "gauge.low")
                }
                .controlSize(.small)
                .help("Afficher ou masquer le moniteur serveur temps réel (CPU / RAM / Disque)")

                // Bouton afficher/masquer le panneau Commandes rapides (identique à Windows)
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        manager.showSnippetsSidebar.toggle()
                    }
                }) {
                    Label("Commandes", systemImage: manager.showSnippetsSidebar ? "bolt.fill" : "bolt")
                }
                .controlSize(.small)
                .help("Afficher ou masquer le panneau latéral Commandes rapides")

                // Sélecteur de thème
                Picker("", selection: $manager.theme) {
                    ForEach(settings.visibleTerminalThemes, id: \.self) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 115)
                .help("Thème de couleurs du terminal")

                // Zoom police
                HStack(spacing: 2) {
                    Button("A-") {
                        manager.fontSize = max(10, manager.fontSize - 1)
                    }
                    .controlSize(.small)
                    .help("Réduire la police (Cmd -)")

                    Button("A+") {
                        manager.fontSize = min(24, manager.fontSize + 1)
                    }
                    .controlSize(.small)
                    .help("Agrandir la police (Cmd +)")
                }

                if let active = manager.activeSession {
                    Button(action: {
                        if let str = NSPasteboard.general.string(forType: .string) {
                            let norm = str.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
                            active.sendString(norm)
                        }
                    }) {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .controlSize(.small)
                    .help("Coller (Cmd+V)")

                    Button(action: { manager.exportActiveLog() }) {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .help("Enregistrer le log du terminal (.txt)")

                    Button(action: { active.reconnect() }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .help("Reconnecter ce terminal")

                    Button(action: { active.openExternalTerminal() }) {
                        Label("Terminal.app", systemImage: "macwindow.badge.plus")
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(NSColor.controlBackgroundColor))
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)
            .zIndex(1)

            // Barre HUD Moniteur Serveur temps réel (CPU / RAM / Disque / Uptime)
            if manager.showServerHUD, let t = manager.telemetry {
                Divider()
                HStack(spacing: 14) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text(t.hostname)
                            .font(.system(.caption2, design: .monospaced))
                            .fontWeight(.semibold)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "cpu").font(.caption2).foregroundColor(.cyan)
                        Text("Load: \(t.cpuLoad)")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "memorychip").font(.caption2).foregroundColor(t.ramPercent > 85 ? .red : .purple)
                        Text("RAM: \(t.ramText) (\(Int(t.ramPercent))%)")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "internaldrive").font(.caption2).foregroundColor(t.diskPercent > 85 ? .orange : .green)
                        Text("Disque: \(t.diskText) (\(Int(t.diskPercent))%)")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    if !t.uptime.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "clock").font(.caption2).foregroundColor(.secondary)
                            Text(t.uptime)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Button(action: { manager.refreshTelemetry() }) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                    .help("Actualiser les métriques serveur")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color(NSColor.windowBackgroundColor).opacity(0.9))
            }

            Divider()

            HStack(spacing: 0) {
                if let active = manager.activeSession {
                    SSHTerminalView(
                        session: active,
                        showHeader: false,
                        fontSize: manager.fontSize,
                        theme: manager.theme,
                        searchQuery: manager.searchQuery
                    )
                } else {
                    VStack(spacing: 8) {
                        Spacer()
                        Text("Aucun terminal actif")
                            .foregroundColor(.secondary)
                        Button("Ouvrir un Terminal SSH") {
                            manager.addTab()
                        }
                        .buttonStyle(.borderedProminent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if manager.showSnippetsSidebar {
                    Divider()
                    quickCommandsSidebar
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
        .sheet(isPresented: $manager.showingSnippetsManager) {
            VStack(alignment: .leading, spacing: 12) {
                Text("⚡ Commandes rapides (Snippets SSH)")
                    .font(.headline)

                List {
                    ForEach(settings.snippets) { snippet in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snippet.name).font(.subheadline).fontWeight(.medium)
                                Text(snippet.command)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(action: {
                                settings.snippets.removeAll { $0.id == snippet.id }
                            }) {
                                Image(systemName: "trash").foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 180)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("Ajouter un snippet :").font(.caption).fontWeight(.semibold)
                    TextField("Nom (ex: Redémarrer Nginx)", text: $manager.newSnippetName)
                    TextField("Commande (ex: sudo systemctl reload nginx)", text: $manager.newSnippetCommand)
                }

                HStack {
                    Button("Ajouter") {
                        let n = manager.newSnippetName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let c = manager.newSnippetCommand.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !n.isEmpty, !c.isEmpty else { return }
                        settings.snippets.append(CommandSnippet(name: n, command: c))
                        manager.newSnippetName = ""
                        manager.newSnippetCommand = ""
                    }
                    .disabled(manager.newSnippetName.trimmingCharacters(in: .whitespaces).isEmpty || manager.newSnippetCommand.trimmingCharacters(in: .whitespaces).isEmpty)

                    Spacer()

                    Button("Fermer") {
                        manager.showingSnippetsManager = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
            .frame(width: 480)
        }
    }

    private var quickCommandsSidebar: some View {
        let accent = settings.applyThemeToWholeApp ? settings.terminalTheme.accentSwiftUIColor : Color.accentColor
        let isLight = (settings.appearance == .light)
        let cardBg = settings.applyThemeToWholeApp
            ? settings.terminalTheme.chromeTint(isLight: isLight)
            : Color(NSColor.textBackgroundColor)

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "bolt.fill")
                    .font(.caption)
                    .foregroundColor(accent)
                Text("COMMANDES RAPIDES")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: { manager.showingSnippetsManager = true }) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundColor(accent)
                }
                .buttonStyle(.plain)
                .help("Ajouter ou gérer les commandes rapides")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(settings.snippets) { snippet in
                        Button(action: {
                            if let active = manager.activeSession {
                                active.sendString("\(snippet.command)\r")
                            }
                        }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(snippet.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Text(snippet.command)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(accent)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(cardBg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(accent.opacity(0.26), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("Exécuter : \(snippet.command)")
                        .contextMenu {
                            Button(role: .destructive) {
                                settings.snippets.removeAll { $0.id == snippet.id }
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 235)
        .background(Color(NSColor.controlBackgroundColor).opacity(0.6))
    }
}
