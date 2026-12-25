import AppKit
import Combine
import SwiftUI

@MainActor
public class MainWindowState: ObservableObject {
    @Published public var profileStore = ProfileStore()
    @Published public var hostKeyManager = HostKeyManager()
    @Published public var localFS = LocalFileSystem()
    @Published public var remoteFS = RealRemoteFileSystem()
    @Published public var queueManager = TransferQueueManager()
    @Published public var sftpWindowState = SFTPWindowState()
    @Published public var consoleState = ConsoleState()
    @Published public var terminalManager = MultiTerminalManager()
    @Published public var tunnelManager = SSHTunnelManager()
    @Published public var tunnelsUIState = TunnelsUIState()
    @Published public var editManager = RemoteEditManager()

    @Published public var profile = SSHProfile()
    @Published public var password = ""
    @Published public var otpCode = ""
    @Published public var isConnecting = false
    @Published public var activeTab: Int = 0 { // 0 = SFTP, 1 = Console SSH, 2 = Tunnels & Proxy, 3 = Chat Serveur
        didSet {
            chatManager.isChatTabActive = (activeTab == 3)
        }
    }
    @Published public var syncManager = FolderSyncManager()
    @Published public var showingFolderSync = false
    @Published public var chatManager = ServerChatManager()
    private var chatCancellable: AnyCancellable?
    @Published public var profileSearchQuery = ""

    public var filteredProfiles: [SSHProfile] {
        let q = profileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return profileStore.profiles }
        return profileStore.profiles.filter {
            $0.name.lowercased().contains(q)
                || $0.host.lowercased().contains(q)
                || $0.username.lowercased().contains(q)
        }
    }

    // Client Key Manager sheet
    @Published public var showingKeyManager = false
    @Published public var keyManagerName = "id_ed25519_macvise"
    @Published public var keyManagerAlgorithm = "ed25519"
    @Published public var generatedPublicKey = ""
    @Published public var keyManagerStatus = ""

    // Host Key Manager & Verification sheet (V5)
    @Published public var showingHostKeyManager = false
    @Published public var showingHostKeyPrompt = false
    @Published public var pendingHostKeyResult: HostKeyVerificationResult? = nil

    // Assistant 1er lancement, Réglages & À propos / Easter Eggs
    @Published public var showingOnboarding = false
    @Published public var showingSettings = false
    @Published public var showingAbout = false
    @Published public var showingHackerEasterEgg = false
    @Published public var showingMatrixRain = false
    @Published public var showingSnake = false
    @Published public var showingMarsEasterEgg = false
    public let logoTapCounter = SecretTapCounter(required: 7)

    public init() {
        queueManager.remoteFS = remoteFS
        queueManager.localFS = localFS
        terminalManager.remoteFS = remoteFS
        editManager.attach(remoteFS: remoteFS)

        remoteFS.onLog = { [weak self] msg in
            self?.consoleState.appendLog(msg)
        }
        tunnelManager.onLog = { [weak self] msg in
            self?.consoleState.appendLog(msg)
        }

        // Easter Egg #3 : 5 clics rapides sur l'onglet "Transferts" -> Snake SSH
        sftpWindowState.onSecretSnake = { [weak self] in
            self?.showingSnake = true
        }
        // Easter Egg #1 : Konami Code
        KonamiDetector.shared.installIfNeeded()

        chatCancellable = chatManager.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        applySettings()

        // Charger automatiquement le premier profil enregistré s'il existe
        if let first = profileStore.profiles.first {
            selectProfile(first)
        }

        // Ouvrir l'assistant de bienvenue au premier lancement
        if !AppSettings.shared.hasCompletedOnboarding {
            showingOnboarding = true
        }
    }

    public func applySettings() {
        let s = AppSettings.shared
        terminalManager.theme = s.terminalTheme
        terminalManager.fontSize = CGFloat(s.terminalFontSize)
        queueManager.conflictPolicy = s.defaultConflictPolicy
        s.applyAppAppearance()
        s.applySystemMenuLocalization()
        objectWillChange.send()
    }

    public func selectProfile(_ selected: SSHProfile) {
        self.profile = selected
        self.profileStore.selectedProfileId = selected.id
        if selected.rememberPassword {
            self.password = profileStore.loadPasswordFromKeychain(profileId: selected.id) ?? ""
        } else {
            self.password = ""
        }
        self.remoteFS.errorMessage = nil
        objectWillChange.send()
    }

    public func createNewProfile() {
        let newP = SSHProfile(name: "Nouveau Serveur", host: "", port: 22, username: "root")
        self.profile = newP
        self.password = ""
        self.profileStore.selectedProfileId = nil
        self.remoteFS.errorMessage = nil
        objectWillChange.send()
    }

    public func saveCurrentProfile() {
        profileStore.saveProfile(profile, password: password)
        objectWillChange.send()
    }

    public func handleConnect() {
        // Easter Egg #4 : Mode Hacker Hollywood 🎬
        if EasterEggTrigger.isHackerTrigger(profile.host) {
            showingHackerEasterEgg = true
            objectWillChange.send()
            return
        }
        // Easter Egg #3 (raccourci) : hôte "snake"
        if profile.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "snake" {
            showingSnake = true
            objectWillChange.send()
            return
        }
        // Easter Egg #6 : Connexion SSH vers Mars 🚀
        if EasterEggTrigger.isMarsTrigger(profile.host) {
            showingMarsEasterEgg = true
            objectWillChange.send()
            return
        }

        if !profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            profileStore.saveProfile(profile, password: password)
        }

        isConnecting = true
        Task {
            // Vérification de l'empreinte SHA-256 du serveur (SSH/SFTP uniquement)
            if !profile.isFTP && profile.jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let verify = await hostKeyManager.scanAndVerify(host: profile.host, port: profile.port)
                switch verify {
                case .unknown, .mismatch:
                    self.pendingHostKeyResult = verify
                    self.showingHostKeyPrompt = true
                    self.isConnecting = false
                    self.objectWillChange.send()
                    return
                case .trusted, .scanUnavailable:
                    break
                }
            }
            await proceedWithActualConnect()
        }
    }

    public func acceptHostKeyAndConnect(savePermanently: Bool) {
        if savePermanently, let res = pendingHostKeyResult {
            switch res {
            case .unknown(let keyType, let fp):
                hostKeyManager.trustAndSave(host: profile.host, port: profile.port, keyType: keyType, fingerprint: fp)
            case .mismatch(_, let actual, let keyType):
                hostKeyManager.trustAndSave(host: profile.host, port: profile.port, keyType: keyType, fingerprint: actual)
            default:
                break
            }
        }
        showingHostKeyPrompt = false
        pendingHostKeyResult = nil
        isConnecting = true
        Task {
            await proceedWithActualConnect()
        }
    }

    private func proceedWithActualConnect() async {
        do {
            remoteFS.otpCode = otpCode.trimmingCharacters(in: .whitespacesAndNewlines)
            try await remoteFS.connect(profile: profile, password: password)
            if !profile.initialLocalDir.isEmpty {
                localFS.navigateTo(path: profile.initialLocalDir, recordHistory: false)
            }
            if !profile.isFTP {
                tunnelManager.configure(profile: profile, password: password)
                terminalManager.startInitialSession(profile: profile, password: password, otpCode: remoteFS.otpCode)
                // H7 : le chat serveur n'est plus démarré automatiquement à la connexion (désactivé par défaut)
                if UserDefaults.standard.bool(forKey: "macvise.chat.enabled") {
                    chatManager.start(remoteFS: remoteFS)
                }
                if profile.socksEnabled {
                    tunnelManager.startSocks(port: profile.socksPort)
                }
            } else {
                activeTab = 0
            }
        } catch {
            print("Erreur de connexion: \(error)")
        }
        isConnecting = false
        objectWillChange.send()
    }

    public func handleDisconnect() {
        terminalManager.stopAll()
        tunnelManager.stopAll()
        editManager.stopAll()
        chatManager.stop()
        activeTab = 0
        Task {
            await remoteFS.disconnect()
            objectWillChange.send()
        }
    }

    public func pickSSHKeyFile() {
        let panel = NSOpenPanel()
        panel.title = "Sélectionner une clé privée SSH"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url {
            profile.keyPath = url.path
            objectWillChange.send()
        }
    }

    public func generateKey() {
        let res = ProfileStore.generateSSHKey(named: keyManagerName, algorithm: keyManagerAlgorithm)
        keyManagerStatus = res.message
        if res.success {
            profile.keyPath = res.privatePath
            generatedPublicKey = res.publicKey
        }
        objectWillChange.send()
    }

    private func promptPassphrase(title: String, message: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Valider")
        alert.addButton(withTitle: "Annuler")
        let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.placeholderString = "Mot de passe (min. 4 caractères)"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return input.stringValue
    }

    private func showInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    public func exportEncryptedVault() {
        guard let pass = promptPassphrase(
            title: "Exporter le coffre-fort chiffré (.macvise)",
            message: "Choisis un mot de passe pour chiffrer tes serveurs et mots de passe (AES-256-GCM, compatible Mac ↔ Windows)."
        ) else { return }
        guard pass.count >= 4 else {
            showInfoAlert(title: "Mot de passe trop court", message: "Utilise au moins 4 caractères.")
            return
        }
        guard let data = profileStore.exportEncryptedVault(passphrase: pass) else {
            showInfoAlert(title: "Erreur d'export", message: "Impossible de créer le coffre-fort chiffré.")
            return
        }
        let panel = NSSavePanel()
        panel.title = "Enregistrer le coffre-fort MacVise (.macvise)"
        panel.nameFieldStringValue = "macvise_vault.macvise"
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url, options: .atomic)
            showInfoAlert(title: "Export réussi", message: "\(profileStore.profiles.count) serveur(s) exporté(s) et chiffré(s) dans \(url.lastPathComponent).")
        }
    }

    public func importEncryptedVault() {
        let panel = NSOpenPanel()
        panel.title = "Importer un coffre-fort chiffré (.macvise)"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        guard let pass = promptPassphrase(
            title: "Déverrouiller \(url.lastPathComponent)",
            message: "Saisis le mot de passe utilisé lors de l'export du fichier .macvise."
        ) else { return }
        let res = profileStore.importEncryptedVault(data, passphrase: pass)
        if let err = res.error {
            showInfoAlert(title: "Échec de l'import", message: err)
        } else {
            if res.added > 0, let last = profileStore.profiles.last {
                selectProfile(last)
            }
            objectWillChange.send()
            showInfoAlert(title: "Import réussi", message: "\(res.added) nouveau(x) serveur(s) importé(s) avec leurs mots de passe.")
        }
    }

    public func importFileZilla() {
        let defaultFZ = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/filezilla/sitemanager.xml")
        if FileManager.default.fileExists(atPath: defaultFZ.path) {
            let count = profileStore.importFromFileZilla(url: defaultFZ)
            if count > 0, let last = profileStore.profiles.last {
                selectProfile(last)
                objectWillChange.send()
                showInfoAlert(title: "Import FileZilla réussi", message: "\(count) serveur(s) importé(s) depuis ~/.config/filezilla/sitemanager.xml.")
                return
            }
        }
        let panel = NSOpenPanel()
        panel.title = "Importer depuis FileZilla (sitemanager.xml)"
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let count = profileStore.importFromFileZilla(url: url)
            if count > 0, let last = profileStore.profiles.last {
                selectProfile(last)
            }
            objectWillChange.send()
            showInfoAlert(title: "Import FileZilla", message: count > 0 ? "\(count) serveur(s) importé(s) !" : "Aucun nouveau serveur trouvé dans ce fichier XML.")
        }
    }

    public func exportProfiles() {
        guard let data = profileStore.exportProfilesJSON() else { return }
        let panel = NSSavePanel()
        panel.title = "Exporter les profils MacVise"
        panel.nameFieldStringValue = "macvise_profiles.json"
        if panel.runModal() == .OK, let url = panel.url {
            try? data.write(to: url)
        }
    }

    public func importProfiles() {
        let panel = NSOpenPanel()
        panel.title = "Importer des profils MacVise (.json)"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            let count = profileStore.importProfilesJSON(data)
            if count > 0, let last = profileStore.profiles.last {
                selectProfile(last)
            }
            objectWillChange.send()
        }
    }

    public func importSSHConfig() {
        let count = profileStore.importFromUserSSHConfig()
        if count > 0, let last = profileStore.profiles.last {
            selectProfile(last)
        }
        objectWillChange.send()
    }
}

public struct MainWindow: View {
    @ObservedObject var state: MainWindowState
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject private var konami = KonamiDetector.shared
    @ObservedObject private var updater = UpdateManager.shared
    @Environment(\.controlActiveState) private var controlActiveState

    public init(state: MainWindowState) {
        self.state = state
    }

    public var body: some View {
        VStack(spacing: 0) {
            if state.remoteFS.isConnected {
                connectedView
            } else {
                loginView
            }
        }
        .overlay {
            if state.showingMatrixRain {
                MatrixRainOverlay(onClose: { state.showingMatrixRain = false })
                    .transition(.opacity)
            }
        }
        .onChange(of: konami.triggerCount) { _ in
            // Uniquement la fenêtre active, et pas pendant la frappe dans la Console SSH
            let typingInConsole = state.remoteFS.isConnected && state.activeTab == 1
            if controlActiveState == .key && !typingInConsole {
                state.showingMatrixRain = true
            }
        }
        .sheet(isPresented: $state.showingSnake) {
            SnakeGameView(onClose: { state.showingSnake = false })
        }
        .sheet(isPresented: $updater.showingUpdateSheet) {
            UpdateSheetView(updater: updater)
        }
        .sheet(isPresented: $state.showingMarsEasterEgg) {
            MarsRoverView(onClose: { state.showingMarsEasterEgg = false })
        }
        .sheet(isPresented: $state.showingFolderSync) {
            FolderSyncSheet(
                syncManager: state.syncManager,
                localDir: state.localFS.currentPath,
                remoteDir: state.remoteFS.currentPath,
                remoteFS: state.remoteFS,
                onRefreshLocal: { state.localFS.refresh() },
                onClose: { state.showingFolderSync = false }
            )
        }
        .sheet(isPresented: $state.showingKeyManager) {
            keyManagerSheet
        }
        .sheet(isPresented: $state.showingHostKeyManager) {
            hostKeyManagerSheet
        }
        .sheet(isPresented: $state.showingHostKeyPrompt) {
            hostKeyPromptSheet
        }
        .sheet(isPresented: $state.showingSettings) {
            SettingsView(
                settings: settings,
                onApplyTerminalSettings: { state.applySettings() },
                onRelaunchOnboarding: { state.showingOnboarding = true },
                onShowAbout: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        state.showingAbout = true
                    }
                },
                onClose: { state.showingSettings = false }
            )
        }
        .sheet(isPresented: $state.showingAbout) {
            AboutMacViseView(onClose: { state.showingAbout = false })
        }
        .sheet(isPresented: $state.showingHackerEasterEgg) {
            HackerHollywoodView(
                targetLabel: state.profile.host,
                onClose: { state.showingHackerEasterEgg = false }
            )
        }
        .sheet(isPresented: $state.showingOnboarding) {
            OnboardingWizardView(
                settings: settings,
                profileStore: state.profileStore,
                onFinish: {
                    state.applySettings()
                    if let first = state.profileStore.profiles.first {
                        state.selectProfile(first)
                    }
                    state.showingOnboarding = false
                }
            )
        }
    }

    // MARK: - Vue Connectée (SFTP / Console SSH / Tunnels & Proxy)

    private var connectedView: some View {
        VStack(spacing: 0) {
            // Barre d'état supérieure épinglée
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text("\(state.profile.name) — \(state.profile.username)@\(state.profile.host):\(state.profile.port)")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)

                if state.tunnelManager.isSocksActive || !state.tunnelManager.activeRuleIds.isEmpty {
                    let count = (state.tunnelManager.isSocksActive ? 1 : 0) + state.tunnelManager.activeRuleIds.count
                    Label("\(count) tunnel(s)", systemImage: "network")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.2))
                        .foregroundColor(.green)
                        .cornerRadius(4)
                }

                Spacer()

                Picker("", selection: $state.activeTab) {
                    Text(settings.t("tab_sftp")).tag(0)
                    Text(settings.t("tab_console")).tag(1)
                    Text(settings.t("tab_tunnels")).tag(2)
                    Text(state.chatManager.unreadCount > 0 ? "💬 \(settings.t("tab_chat")) (\(state.chatManager.unreadCount))" : "💬 \(settings.t("tab_chat"))").tag(3)
                }
                .pickerStyle(.segmented)
                .frame(width: 440)

                Spacer()

                Button(action: { state.showingFolderSync = true }) {
                    Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                }
                .controlSize(.small)
                .help("Synchronisation miroir de dossiers (rsync)")

                Button(action: { state.showingSettings = true }) {
                    Image(systemName: "gearshape.fill")
                }
                .controlSize(.small)
                .help("\(settings.t("settings")) (Cmd+,)")

                Button(settings.t("disconnect")) {
                    state.handleDisconnect()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                settings.applyThemeToWholeApp
                    ? settings.terminalTheme.chromeTint(isLight: settings.appearance == .light)
                    : Color(NSColor.controlBackgroundColor)
            )
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(2)
            .zIndex(1)

            Divider()

            Group {
                if state.activeTab == 0 {
                    SFTPDualPaneWindow(
                        profile: $state.profile,
                        localFS: state.localFS,
                        remoteFS: state.remoteFS,
                        queueManager: state.queueManager,
                        terminalManager: state.terminalManager,
                        editManager: state.editManager,
                        consoleState: state.consoleState,
                        windowState: state.sftpWindowState,
                        onSaveProfile: { state.saveCurrentProfile() },
                        onOpenFolderInTerminal: { remoteDir in
                            state.terminalManager.openDirectory(remoteDir)
                            state.activeTab = 1
                        }
                    )
                } else if state.activeTab == 1 {
                    MultiTerminalView(manager: state.terminalManager)
                } else if state.activeTab == 2 {
                    TunnelsView(
                        profile: $state.profile,
                        tunnelManager: state.tunnelManager,
                        uiState: state.tunnelsUIState,
                        onSaveProfile: { state.saveCurrentProfile() }
                    )
                } else {
                    ServerChatView(
                        chatManager: state.chatManager,
                        serverLabel: "\(state.profile.name) (\(state.profile.host))",
                        currentRemotePath: state.remoteFS.currentPath,
                        onOpenSharedPath: { path in
                            state.activeTab = 0
                            Task { await state.remoteFS.navigateTo(path: path) }
                        }
                    )
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
        }
    }

    // MARK: - Vue Connexion avec Barre Latérale de Profils Enregistrés (façon Bitvise)

    private static func badgeColor(for key: String) -> Color {
        switch key {
        case "red": return .red
        case "green": return .green
        case "orange": return .orange
        case "purple": return .purple
        case "gray": return .gray
        default: return .blue
        }
    }

    private var loginView: some View {
        HSplitView {
            // Barre latérale gauche : Serveurs enregistrés
            VStack(spacing: 0) {
                HStack {
                    Text(settings.t("saved_profiles"))
                        .font(.headline)
                    Spacer()
                    Button(action: { state.createNewProfile() }) {
                        Image(systemName: "plus")
                    }
                    .help("Nouveau profil de serveur")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    settings.applyThemeToWholeApp
                        ? settings.terminalTheme.chromeTint(isLight: settings.appearance == .light)
                        : Color(NSColor.controlBackgroundColor)
                )

                Divider()

                // Barre de recherche instantanée dans les profils enregistrés
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("Filtrer les serveurs…", text: $state.profileSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !state.profileSearchQuery.isEmpty {
                        Button(action: { state.profileSearchQuery = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(NSColor.textBackgroundColor))

                Divider()

                if state.filteredProfiles.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "server.rack")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(state.profileStore.profiles.isEmpty ? "Aucun profil sauvegardé.\nConnecte-toi pour enregistrer ton premier serveur !" : "Aucun serveur ne correspond à « \(state.profileSearchQuery) »")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                        Spacer()
                    }
                } else {
                    List(state.filteredProfiles) { saved in
                        let isSel = (saved.id == state.profile.id)
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Self.badgeColor(for: saved.tagColor))
                                .frame(width: 9, height: 9)
                            Image(systemName: "server.rack")
                                .foregroundColor(isSel ? .accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(saved.name)
                                    .font(.subheadline)
                                    .fontWeight(isSel ? .semibold : .regular)
                                    .lineLimit(1)
                                Text("\(saved.username)@\(saved.host):\(saved.port)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .background(isSel ? Color.accentColor.opacity(0.15) : Color.clear)
                        .cornerRadius(6)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            state.selectProfile(saved)
                            state.handleConnect()
                        }
                        .onTapGesture(count: 1) {
                            state.selectProfile(saved)
                        }
                        .contextMenu {
                            Button("Connecter") {
                                state.selectProfile(saved)
                                state.handleConnect()
                            }
                            Button("Dupliquer") {
                                let copy = state.profileStore.duplicateProfile(saved)
                                state.selectProfile(copy)
                            }
                            Divider()
                            Button("Supprimer", role: .destructive) {
                                state.profileStore.deleteProfile(id: saved.id)
                                if state.profile.id == saved.id {
                                    if let next = state.profileStore.profiles.first {
                                        state.selectProfile(next)
                                    } else {
                                        state.createNewProfile()
                                    }
                                }
                            }
                        }
                    }
                }

                Divider()

                HStack(spacing: 6) {
                    Button(action: { state.showingKeyManager = true }) {
                        Label(settings.t("keys"), systemImage: "key.fill")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .help("Gestionnaire de clés SSH client")

                    Button(action: { state.showingHostKeyManager = true }) {
                        Label(settings.t("hosts"), systemImage: "checkmark.shield.fill")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .help("Gestionnaire d'empreintes SHA-256 des serveurs (Host Key Manager)")

                    Menu {
                        Button("Importer coffre-fort chiffré (.macvise)...") {
                            state.importEncryptedVault()
                        }
                        Button("Exporter coffre-fort chiffré (.macvise)...") {
                            state.exportEncryptedVault()
                        }
                        Divider()
                        Button("Importer FileZilla (sitemanager.xml)...") {
                            state.importFileZilla()
                        }
                        Button("Importer ~/.ssh/config") {
                            state.importSSHConfig()
                        }
                        Divider()
                        Button("Importer profils (.json)...") {
                            state.importProfiles()
                        }
                        Button("Exporter profils (.json)...") {
                            state.exportProfiles()
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.square")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 26)
                    .help("Importer / Exporter les profils")

                    Spacer()
                }
                .padding(8)
                .background(Color(NSColor.controlBackgroundColor))
            }
            .frame(minWidth: 210, idealWidth: 240, maxWidth: 300)

            // Volet droit : Formulaire de connexion Bitvise
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    Group {
                        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png")
                            ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                           let nsImg = NSImage(contentsOf: iconURL) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 52, height: 52)
                        } else {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 38))
                                .foregroundColor(.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Easter Egg #1 : 7 clics rapides sur le logo -> pluie Matrix
                        if state.logoTapCounter.tap() {
                            state.showingMatrixRain = true
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MacVise SSH & SFTP")
                            .font(.title2)
                            .fontWeight(.bold)
                        Text(settings.t("subtitle"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    Button(action: { state.showingSettings = true }) {
                        Label(settings.t("settings"), systemImage: "gearshape.fill")
                    }
                    .controlSize(.small)
                    .help("Langue, Thèmes & Options (Cmd+,)")
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)

                Divider()

                Form {
                    Section(settings.t("remote_server")) {
                        Picker("Protocole :", selection: Binding(
                            get: { state.profile.effectiveProtocol },
                            set: { newProto in
                                let oldProto = state.profile.effectiveProtocol
                                state.profile.connectionProtocol = newProto
                                if newProto == .sftp && state.profile.port == 21 {
                                    state.profile.port = 22
                                } else if (newProto == .ftp || newProto == .ftps) && (oldProto == .sftp && state.profile.port == 22) {
                                    state.profile.port = 21
                                }
                                if newProto != .sftp {
                                    state.profile.authMethod = .password
                                }
                            }
                        )) {
                            ForEach(ConnectionProtocol.allCases, id: \.self) { proto in
                                Text(proto.rawValue).tag(proto)
                            }
                        }
                        .pickerStyle(.segmented)

                        if state.profile.effectiveProtocol == .ftp {
                            Text("⚠️ FTP classique (non chiffré) — utilisez FTPS (TLS) ou SFTP si votre serveur le supporte.")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }

                        TextField(settings.t("profile_name"), text: $state.profile.name)
                        TextField(settings.t("host_ip"), text: $state.profile.host)
                        TextField(settings.t("port"), text: Binding(
                            get: { String(state.profile.port) },
                            set: { state.profile.port = Int($0) ?? (state.profile.isFTP ? 21 : 22) }
                        ))
                        if !state.profile.isFTP {
                            TextField(settings.t("jump_host"), text: $state.profile.jumpHost)
                        }
                        HStack {
                            Text("Pastille couleur :")
                            Spacer()
                            ForEach(["blue", "red", "green", "orange", "purple", "gray"], id: \.self) { colorKey in
                                Button(action: { state.profile.tagColor = colorKey }) {
                                    Circle()
                                        .fill(Self.badgeColor(for: colorKey))
                                        .frame(width: 15, height: 15)
                                        .overlay(
                                            Circle()
                                                .stroke(Color.primary, lineWidth: state.profile.tagColor == colorKey ? 2 : 0)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Section(settings.t("auth")) {
                        TextField(settings.t("username"), text: $state.profile.username)

                        Picker(settings.t("method"), selection: $state.profile.authMethod) {
                            ForEach(AuthMethod.allCases, id: \.self) { method in
                                Text(method.rawValue).tag(method)
                            }
                        }

                        if state.profile.authMethod == .password {
                            SecureField(settings.t("password"), text: $state.password)
                            Toggle(settings.t("remember_keychain"), isOn: $state.profile.rememberPassword)
                                .font(.caption)
                        } else if state.profile.authMethod == .publicKey {
                            HStack {
                                TextField("Chemin de la clé privée :", text: $state.profile.keyPath)
                                Button("Parcourir...") {
                                    state.pickSSHKeyFile()
                                }
                                .controlSize(.small)
                            }
                            SecureField("Passphrase de la clé (si chiffrée) :", text: $state.password)
                            Toggle(settings.t("remember_keychain"), isOn: $state.profile.rememberPassword)
                                .font(.caption)
                        } else if state.profile.authMethod == .keyboardInteractive {
                            SecureField(settings.t("password"), text: $state.password)
                            TextField("Code 2FA / OTP (si requis) :", text: $state.otpCode)
                            Toggle(settings.t("remember_keychain"), isOn: $state.profile.rememberPassword)
                                .font(.caption)
                        }

                        Toggle("Agent Forwarding SSH (ssh -A)", isOn: $state.profile.enableAgentForwarding)
                            .font(.caption)
                    }

                    Section(settings.t("options_section")) {
                        TextField("Distant :", text: $state.profile.initialRemoteDir)
                        TextField("Local :", text: $state.profile.initialLocalDir)
                        Toggle("Démarrer le Proxy SOCKS5 automatiquement (port \(state.profile.socksPort))", isOn: $state.profile.socksEnabled)
                            .font(.caption)
                        Toggle("Reconnexion automatique du tunnel SFTP après veille/coupure", isOn: $state.profile.autoReconnect)
                            .font(.caption)
                    }
                }
                .modifier(CompatGroupedFormStyleModifier())
                .frame(maxWidth: 560)

                if let err = state.remoteFS.errorMessage, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal, 20)
                        .multilineTextAlignment(.center)
                }

                // Boutons Sauvegarder & Login
                HStack(spacing: 12) {
                    Spacer()

                    Button(action: { state.saveCurrentProfile() }) {
                        Label(settings.t("save_profile"), systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.large)
                    .disabled(state.profile.host.isEmpty)

                    Button(action: { state.handleConnect() }) {
                        if state.isConnecting {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.horizontal, 12)
                        } else {
                            Label(settings.t("login"), systemImage: "bolt.fill")
                                .frame(minWidth: 160)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(state.isConnecting || state.profile.host.isEmpty || state.profile.username.isEmpty)

                    Spacer()
                }
                .padding(.bottom, 18)
            }
            .frame(minWidth: 540, minHeight: 520)
        }
    }

    // MARK: - Client Key Manager Sheet

    private var keyManagerSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "key.fill")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gestionnaire de Clés SSH (Client Key Manager)")
                        .font(.headline)
                    Text("Génère une paire de clés Ed25519 ou RSA 4096 sécurisée dans ~/.ssh/")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            HStack(spacing: 8) {
                Picker("Algorithme", selection: $state.keyManagerAlgorithm) {
                    Text("Ed25519").tag("ed25519")
                    Text("RSA 4096").tag("rsa")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)

                TextField("Nom de la clé (ex: id_ed25519_macvise)", text: $state.keyManagerName)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                Button("Générer") {
                    state.generateKey()
                }
                .buttonStyle(.borderedProminent)
            }

            if !state.keyManagerStatus.isEmpty {
                Text(state.keyManagerStatus)
                    .font(.caption)
                    .foregroundColor(.green)
            }

            if !state.generatedPublicKey.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Clé publique (.pub) à copier sur ton serveur (~/.ssh/authorized_keys) :")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ScrollView {
                        Text(state.generatedPublicKey)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 70)
                    .padding(6)
                    .background(Color(NSColor.textBackgroundColor))
                    .cornerRadius(6)

                    HStack(spacing: 8) {
                        Button("Copier la clé publique") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(state.generatedPublicKey, forType: .string)
                        }
                        .controlSize(.small)

                        if state.remoteFS.isConnected {
                            Button("Installer sur ce serveur") {
                                Task {
                                    let ok = await state.remoteFS.installPublicKey(state.generatedPublicKey)
                                    state.keyManagerStatus = ok
                                        ? "✅ Clé installée dans ~/.ssh/authorized_keys !"
                                        : "❌ Échec de l'installation sur le serveur."
                                }
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            Spacer()

            HStack {
                Spacer()
                Button("Fermer") {
                    state.showingKeyManager = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 500, height: 340)
    }

    // MARK: - Host Key Verification Prompt (V5 — Empreinte SHA-256 façon Bitvise)

    private var hostKeyPromptSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            let isMismatch: Bool = {
                if case .mismatch = state.pendingHostKeyResult { return true }
                return false
            }()

            HStack(spacing: 12) {
                Image(systemName: isMismatch ? "exclamationmark.shield.fill" : "checkmark.shield.fill")
                    .font(.system(size: 36))
                    .foregroundColor(isMismatch ? .red : .orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isMismatch ? "ALERTE : La clé du serveur a changé !" : "Nouvelle clé d'hôte SSH (Host Key)")
                        .font(.headline)
                        .foregroundColor(isMismatch ? .red : .primary)
                    Text("\(state.profile.host):\(state.profile.port)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            if case .unknown(let keyType, let fp) = state.pendingHostKeyResult {
                Text("Première connexion à ce serveur. Vérifiez l'empreinte SHA-256 avant de continuer :")
                    .font(.caption)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Type : \(keyType)")
                        .font(.caption)
                        .fontWeight(.semibold)
                    Text(fp)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(6)
            } else if case .mismatch(let expected, let actual, let keyType) = state.pendingHostKeyResult {
                Text("ATTENTION : L'empreinte de ce serveur ne correspond plus à celle enregistrée (réinstallation du serveur ou attaque Man-in-the-Middle possible).")
                    .font(.caption)
                    .foregroundColor(.red)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Type : \(keyType)").font(.caption).fontWeight(.semibold)
                    Text("Attendue : \(expected)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text("Reçue    : \(actual)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.red)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .cornerRadius(6)
            }

            Spacer()

            HStack(spacing: 10) {
                Button("Annuler", role: .cancel) {
                    state.showingHostKeyPrompt = false
                    state.pendingHostKeyResult = nil
                }
                Spacer()
                Button("Accepter pour cette session") {
                    state.acceptHostKeyAndConnect(savePermanently: false)
                }
                Button("Accepter et enregistrer") {
                    state.acceptHostKeyAndConnect(savePermanently: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 520, height: 290)
    }

    // MARK: - Host Key Manager Sheet (Liste des empreintes enregistrées)

    private var hostKeyManagerSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title2)
                    .foregroundColor(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gestionnaire de Clés d'Hôtes (Host Key Manager)")
                        .font(.headline)
                    Text("Empreintes SHA-256 de confiance enregistrées par MacVise")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            if state.hostKeyManager.knownHosts.isEmpty {
                VStack {
                    Spacer()
                    Text("Aucune empreinte de serveur enregistrée pour le moment.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(state.hostKeyManager.knownHosts) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(entry.host):\(entry.port) (\(entry.keyType))")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text(entry.fingerprint)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            state.hostKeyManager.removeEntry(id: entry.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Fermer") {
                    state.showingHostKeyManager = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 540, height: 340)
    }
}

private struct CompatGroupedFormStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.formStyle(.grouped)
        } else {
            content
        }
    }
}
