import AppKit
import SwiftUI

public final class OnboardingState: ObservableObject {
    @Published public var step: Int = 0 // 0 = Langue, 1 = Thème, 2 = Serveurs
    @Published public var srvName: String = ""
    @Published public var srvHost: String = ""
    @Published public var srvPort: String = "22"
    @Published public var srvUser: String = "root"
    @Published public var srvAuth: AuthMethod = .password
    @Published public var srvPassword: String = ""
    @Published public var srvKeyPath: String = "~/.ssh/id_ed25519"
    @Published public var addedCount: Int = 0
    @Published public var feedbackMsg: String = ""

    public init() {}
}

/// Assistant de premier lancement : Langue -> Thème & Apparence -> Enregistrement de tous tes serveurs
public struct OnboardingWizardView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var profileStore: ProfileStore
    @StateObject private var wizard = OnboardingState()
    let onFinish: () -> Void

    public init(
        settings: AppSettings,
        profileStore: ProfileStore,
        onFinish: @escaping () -> Void
    ) {
        self.settings = settings
        self.profileStore = profileStore
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header avec Logo MacVise + barre de progression des 3 étapes
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png")
                        ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                       let nsImg = NSImage(contentsOf: iconURL) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 56, height: 56)
                    } else {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 40))
                            .foregroundColor(.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(settings.t("welcome_title"))
                            .font(.title2)
                            .fontWeight(.bold)
                        Text(settings.t("welcome_sub"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }

                // Indicateur des 3 étapes
                HStack(spacing: 8) {
                    stepPill(index: 0, title: settings.t("step_lang"))
                    stepPill(index: 1, title: settings.t("step_theme"))
                    stepPill(index: 2, title: settings.t("step_servers"))
                }
            }
            .padding(18)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Contenu de l'étape active
            Group {
                if wizard.step == 0 {
                    stepLanguageView
                } else if wizard.step == 1 {
                    stepThemeView
                } else {
                    stepServersView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)

            Divider()

            // Barre de boutons en bas
            HStack {
                if wizard.step > 0 {
                    Button(settings.t("back")) {
                        wizard.step -= 1
                    }
                } else {
                    Button(settings.t("skip")) {
                        settings.hasCompletedOnboarding = true
                        onFinish()
                    }
                    .foregroundColor(.secondary)
                }

                Spacer()

                if wizard.step < 2 {
                    Button(settings.t("next")) {
                        wizard.step += 1
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button(settings.t("finish")) {
                        // Si l'utilisateur a rempli un serveur sans cliquer "+ Ajouter", on l'enregistre aussi !
                        if !wizard.srvHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            addServerToStore()
                        }
                        settings.hasCompletedOnboarding = true
                        onFinish()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(16)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .frame(width: 640, height: 540)
    }

    private func stepPill(index: Int, title: String) -> some View {
        let active = (wizard.step == index)
        let done = (wizard.step > index)
        return Button(action: { wizard.step = index }) {
            HStack(spacing: 6) {
                Image(systemName: done ? "checkmark.circle.fill" : (active ? "circle.inset.filled" : "circle"))
                    .foregroundColor(done ? .green : (active ? .accentColor : .secondary))
                Text(title)
                    .font(.caption)
                    .fontWeight(active ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(active ? Color.accentColor.opacity(0.18) : Color(NSColor.textBackgroundColor).opacity(0.5))
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Étape 1 : Choix de la Langue

    private var stepLanguageView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(settings.t("language_label"))
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(AppLanguage.allCases, id: \.self) { lang in
                    let isSelected = (settings.language == lang)
                    Button(action: {
                        settings.language = lang
                    }) {
                        HStack {
                            Text(lang.displayName)
                                .font(.title3)
                                .fontWeight(isSelected ? .bold : .regular)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.accentColor)
                                    .font(.title3)
                            }
                        }
                        .padding(16)
                        .background(isSelected ? Color.accentColor.opacity(0.18) : Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: isSelected ? 2 : 1)
                        )
                        .cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("La langue s'applique immédiatement à l'interface ainsi qu'à la barre de menus macOS (Fichier, Édition, Présentation, Fenêtre, Aide).")
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer()
        }
    }

    // MARK: - Étape 2 : Choix de l'Apparence & Thème Terminal

    private var stepThemeView: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(settings.t("appearance_label"))
                    .font(.headline)
                Picker("", selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { app in
                        Text(app.label(lang: settings.language)).tag(app)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(settings.t("terminal_theme_label"))
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(settings.visibleTerminalThemes, id: \.self) { theme in
                        let isSelected = (settings.terminalTheme == theme)
                        Button(action: { settings.terminalTheme = theme }) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(theme.rawValue)
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                    Spacer()
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.accentColor)
                                    }
                                }
                                // Mini aperçu réel du terminal
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("root@server:~# ls -la")
                                    Text("drwxr-xr-x  logs/")
                                    Text("-rw-r--r--  nginx.conf")
                                }
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(Color(nsColor: theme.fgColor))
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: theme.bgColor))
                                .cornerRadius(5)
                            }
                            .padding(10)
                            .background(Color(NSColor.controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(isSelected ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: isSelected ? 2 : 1)
                            )
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Toggle(settings.t("apply_theme_whole_app"), isOn: $settings.applyThemeToWholeApp)
                .font(.subheadline)

            HStack {
                Text(settings.t("font_size_label"))
                    .font(.subheadline)
                Slider(value: $settings.terminalFontSize, in: 10...20, step: 1)
                    .frame(width: 180)
                Text("\(Int(settings.terminalFontSize)) pt")
                    .font(.system(.caption, design: .monospaced))
            }

            Spacer()
        }
    }

    // MARK: - Étape 3 : Enregistrer tous ses serveurs

    private var stepServersView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Enregistre tes serveurs SSH maintenant (ou plus tard)")
                    .font(.headline)
                Spacer()
                Button("Importer ~/.ssh/config") {
                    let count = profileStore.importFromUserSSHConfig()
                    wizard.addedCount += count
                    wizard.feedbackMsg = count > 0
                        ? "✅ \(count) serveur(s) importé(s) depuis ~/.ssh/config !"
                        : "Aucun nouveau serveur trouvé dans ~/.ssh/config."
                }
                .controlSize(.small)
            }

            // Formulaire d'ajout rapide
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Nom (ex: Mon VPS)", text: $wizard.srvName)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                    TextField("IP / Hôte (ex: 192.168.1.42)", text: $wizard.srvHost)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                    TextField("Port", text: $wizard.srvPort)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 65)
                }

                HStack(spacing: 8) {
                    TextField("Utilisateur (root)", text: $wizard.srvUser)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 120)

                    Picker("", selection: $wizard.srvAuth) {
                        Text("Mot de passe").tag(AuthMethod.password)
                        Text("Clé SSH").tag(AuthMethod.publicKey)
                    }
                    .frame(width: 120)

                    if wizard.srvAuth == .password {
                        SecureField("Mot de passe (sauvé dans Keychain)", text: $wizard.srvPassword)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    } else {
                        TextField("~/.ssh/id_ed25519", text: $wizard.srvKeyPath)
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    }

                    Button(action: addServerToStore) {
                        Label("Ajouter", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(wizard.srvHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(10)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)

            if !wizard.feedbackMsg.isEmpty {
                Text(wizard.feedbackMsg)
                    .font(.caption)
                    .foregroundColor(.green)
            }

            // Liste des serveurs déjà enregistrés
            Text("Serveurs enregistrés (\(profileStore.profiles.count)) :")
                .font(.caption)
                .foregroundColor(.secondary)

            if profileStore.profiles.isEmpty {
                VStack {
                    Spacer()
                    Text("Ajoute un ou plusieurs serveurs ci-dessus, puis clique sur « \(settings.t("finish")) ».")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(profileStore.profiles) { srv in
                    HStack {
                        Image(systemName: "server.rack")
                            .foregroundColor(.accentColor)
                        Text(srv.name).fontWeight(.semibold)
                        Text("\(srv.username)@\(srv.host):\(srv.port)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button(role: .destructive) {
                            profileStore.deleteProfile(id: srv.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .frame(minHeight: 110)
            }
        }
    }

    private func addServerToStore() {
        let host = wizard.srvHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        let user = wizard.srvUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "root" : wizard.srvUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = wizard.srvName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(user)@\(host)" : wizard.srvName.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(wizard.srvPort) ?? 22

        let profile = SSHProfile(
            name: name,
            host: host,
            port: port,
            username: user,
            authMethod: wizard.srvAuth,
            keyPath: wizard.srvKeyPath,
            rememberPassword: true
        )
        profileStore.saveProfile(profile, password: wizard.srvPassword)
        wizard.addedCount += 1
        wizard.feedbackMsg = "✅ Serveur « \(name) » enregistré !"
        wizard.srvName = ""
        wizard.srvHost = ""
        wizard.srvPort = "22"
        wizard.srvPassword = ""
    }
}
