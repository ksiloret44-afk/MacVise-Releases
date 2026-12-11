import AppKit
import Foundation
import SwiftUI

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case fr = "fr"
    case en = "en"
    case es = "es"
    case de = "de"

    public var displayName: String {
        switch self {
        case .fr: return "Français 🇫🇷"
        case .en: return "English 🇬🇧"
        case .es: return "Español 🇪🇸"
        case .de: return "Deutsch 🇩🇪"
        }
    }
}

public enum AppAppearance: String, Codable, CaseIterable, Sendable {
    case system = "system"
    case dark = "dark"
    case light = "light"

    public func label(lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.system, .fr): return "Système (macOS)"
        case (.dark, .fr): return "Sombre"
        case (.light, .fr): return "Clair"
        case (.system, .en): return "System (macOS)"
        case (.dark, .en): return "Dark"
        case (.light, .en): return "Light"
        case (.system, .es): return "Sistema (macOS)"
        case (.dark, .es): return "Oscuro"
        case (.light, .es): return "Claro"
        case (.system, .de): return "System (macOS)"
        case (.dark, .de): return "Dunkel"
        case (.light, .de): return "Hell"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

public struct CommandSnippet: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var command: String

    public init(id: UUID = UUID(), name: String, command: String) {
        self.id = id
        self.name = name
        self.command = command
    }

    public static let defaults: [CommandSnippet] = [
        CommandSnippet(name: "Espace disque (df -h)", command: "df -h"),
        CommandSnippet(name: "RAM & Uptime", command: "free -h && uptime"),
        CommandSnippet(name: "Conteneurs Docker", command: "docker ps -a"),
        CommandSnippet(name: "Ports ouverts", command: "ss -tulnp"),
        CommandSnippet(name: "Services en erreur", command: "systemctl --failed"),
        CommandSnippet(name: "Derniers logs système", command: "tail -n 50 /var/log/syslog 2>/dev/null || journalctl -n 50 --no-pager")
    ]
}

private struct PersistedAppSettings: Codable {
    var language: AppLanguage
    var appearance: AppAppearance
    var terminalTheme: TerminalTheme
    var terminalFontSize: Double
    var defaultConflictPolicy: ConflictPolicy
    var hasCompletedOnboarding: Bool
    var secretThemesUnlocked: Bool? // Optionnel : compatibilité avec les anciens settings.json
    var applyThemeToWholeApp: Bool? // Optionnel : appliquer le thème à toute l'interface
    var autoUpdateEnabled: Bool? // Optionnel : mise à jour automatique au lancement
    var snippets: [CommandSnippet]? // Optionnel : commandes rapides Console SSH
    var chatNickname: String? // Optionnel : pseudo dans le Chat Serveur
}

/// Préférences globales de MacVise (Langue, Thèmes, Apparence, Assistant 1er lancement) + traduction dynamique des menus macOS
@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    @Published public var language: AppLanguage = .fr {
        didSet { persist(); applySystemMenuLocalization() }
    }
    @Published public var appearance: AppAppearance = .dark {
        didSet { persist(); applyAppAppearance() }
    }
    @Published public var terminalTheme: TerminalTheme = .obsidian {
        didSet { persist() }
    }
    @Published public var terminalFontSize: Double = 13 {
        didSet { persist() }
    }
    @Published public var defaultConflictPolicy: ConflictPolicy = .overwrite {
        didSet { persist() }
    }
    @Published public var hasCompletedOnboarding: Bool = false {
        didSet { persist() }
    }
    /// Easter Egg #2 : thèmes secrets Cyberpunk Neon & Retro CRT 1984
    @Published public var secretThemesUnlocked: Bool = false {
        didSet { persist() }
    }
    /// Appliquer la palette du thème choisi à tout le logiciel (pas seulement la console SSH)
    @Published public var applyThemeToWholeApp: Bool = true {
        didSet { persist() }
    }
    /// Vérifier et installer automatiquement les mises à jour au lancement
    @Published public var autoUpdateEnabled: Bool = true {
        didSet { persist() }
    }
    /// Snippets / commandes rapides de la Console SSH
    @Published public var snippets: [CommandSnippet] = CommandSnippet.defaults {
        didSet { persist() }
    }
    /// Pseudo affiché dans le Chat Serveur
    @Published public var chatNickname: String = {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return full.isEmpty ? NSUserName() : full
    }() {
        didSet { persist() }
    }

    public var visibleTerminalThemes: [TerminalTheme] {
        TerminalTheme.available(secretUnlocked: secretThemesUnlocked)
    }

    private let fileURL: URL
    private var isLoading = false

    public init(storageURL: URL? = nil) {
        if let custom = storageURL {
            self.fileURL = custom
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".macvise")
            let dir = appSupport.appendingPathComponent("MacVise", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("settings.json")
        }
        load()
    }

    public func load() {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedAppSettings.self, from: data) else {
            return
        }
        language = decoded.language
        appearance = decoded.appearance
        terminalTheme = decoded.terminalTheme
        terminalFontSize = decoded.terminalFontSize
        defaultConflictPolicy = decoded.defaultConflictPolicy
        hasCompletedOnboarding = decoded.hasCompletedOnboarding
        secretThemesUnlocked = decoded.secretThemesUnlocked ?? false
        applyThemeToWholeApp = decoded.applyThemeToWholeApp ?? true
        autoUpdateEnabled = decoded.autoUpdateEnabled ?? true
        snippets = decoded.snippets ?? CommandSnippet.defaults
        if let nick = decoded.chatNickname, !nick.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chatNickname = nick
        }
    }

    public func persist() {
        guard !isLoading else { return }
        let payload = PersistedAppSettings(
            language: language,
            appearance: appearance,
            terminalTheme: terminalTheme,
            terminalFontSize: terminalFontSize,
            defaultConflictPolicy: defaultConflictPolicy,
            hasCompletedOnboarding: hasCompletedOnboarding,
            secretThemesUnlocked: secretThemesUnlocked,
            applyThemeToWholeApp: applyThemeToWholeApp,
            autoUpdateEnabled: autoUpdateEnabled,
            snippets: snippets,
            chatNickname: chatNickname
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
            SSHSecurityValidator.restrictPermissions(path: fileURL.path, isDirectory: false)
        }
        UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
    }

    public func applyAppAppearance() {
        guard let app = NSApp else { return }
        switch appearance {
        case .system: app.appearance = nil
        case .dark: app.appearance = NSAppearance(named: .darkAqua)
        case .light: app.appearance = NSAppearance(named: .aqua)
        }
    }

    /// Traduit dynamiquement la barre de menus macOS supérieure (Fichier, Édition, Présentation, Fenêtre, Aide)
    public func applySystemMenuLocalization() {
        let applyNow: @MainActor () -> Void = { [weak self] in
            guard let self = self, let mainMenu = NSApp?.mainMenu else { return }
            let map: [String: (fr: String, en: String, es: String, de: String)] = [
                "File": ("Fichier", "File", "Archivo", "Ablage"),
                "Fichier": ("Fichier", "File", "Archivo", "Ablage"),
                "Archivo": ("Fichier", "File", "Archivo", "Ablage"),
                "Ablage": ("Fichier", "File", "Archivo", "Ablage"),

                "Edit": ("Édition", "Edit", "Edición", "Bearbeiten"),
                "Édition": ("Édition", "Edit", "Edición", "Bearbeiten"),
                "Edición": ("Édition", "Edit", "Edición", "Bearbeiten"),
                "Bearbeiten": ("Édition", "Edit", "Edición", "Bearbeiten"),

                "View": ("Présentation", "View", "Visualización", "Darstellung"),
                "Présentation": ("Présentation", "View", "Visualización", "Darstellung"),
                "Visualización": ("Présentation", "View", "Visualización", "Darstellung"),
                "Darstellung": ("Présentation", "View", "Visualización", "Darstellung"),

                "Window": ("Fenêtre", "Window", "Ventana", "Fenster"),
                "Fenêtre": ("Fenêtre", "Window", "Ventana", "Fenster"),
                "Ventana": ("Fenêtre", "Window", "Ventana", "Fenster"),
                "Fenster": ("Fenêtre", "Window", "Ventana", "Fenster"),

                "Help": ("Aide", "Help", "Ayuda", "Hilfe"),
                "Aide": ("Aide", "Help", "Ayuda", "Hilfe"),
                "Ayuda": ("Aide", "Help", "Ayuda", "Hilfe"),
                "Hilfe": ("Aide", "Help", "Ayuda", "Hilfe")
            ]

            for item in mainMenu.items {
                if let titles = map[item.title] {
                    let target: String
                    switch self.language {
                    case .fr: target = titles.fr
                    case .en: target = titles.en
                    case .es: target = titles.es
                    case .de: target = titles.de
                    }
                    item.title = target
                    item.submenu?.title = target
                }
            }
        }
        applyNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            Task { @MainActor in
                applyNow()
            }
        }
    }

    /// Dictionnaire de traduction multilingue FR / EN / ES / DE
    public func t(_ key: String) -> String {
        return Self.translate(key, lang: language)
    }

    public nonisolated static func translate(_ key: String, lang: AppLanguage) -> String {
        let table: [String: [AppLanguage: String]] = [
            "saved_profiles": [.fr: "Profils enregistrés", .en: "Saved Profiles", .es: "Perfiles guardados", .de: "Gespeicherte Profile"],
            "new_profile": [.fr: "Nouveau profil", .en: "New Profile", .es: "Nuevo perfil", .de: "Neues Profil"],
            "keys": [.fr: "Clés", .en: "Keys", .es: "Claves", .de: "Schlüssel"],
            "hosts": [.fr: "Hôtes", .en: "Hosts", .es: "Hosts", .de: "Hosts"],
            "settings": [.fr: "Réglages", .en: "Settings", .es: "Ajustes", .de: "Einstellungen"],
            "login": [.fr: "Se connecter (Login)", .en: "Connect (Login)", .es: "Conectar (Login)", .de: "Verbinden (Login)"],
            "save_profile": [.fr: "Enregistrer le profil", .en: "Save Profile", .es: "Guardar perfil", .de: "Profil speichern"],
            "disconnect": [.fr: "Déconnexion", .en: "Disconnect", .es: "Desconectar", .de: "Trennen"],
            "tab_sftp": [.fr: "Explorateur SFTP", .en: "SFTP Browser", .es: "Explorador SFTP", .de: "SFTP-Explorer"],
            "tab_console": [.fr: "Console SSH", .en: "SSH Console", .es: "Consola SSH", .de: "SSH-Konsole"],
            "tab_tunnels": [.fr: "Tunnels & Proxy", .en: "Tunnels & Proxy", .es: "Túneles y Proxy", .de: "Tunnel & Proxy"],
            "tab_chat": [.fr: "Chat", .en: "Chat", .es: "Chat", .de: "Chat"],
            "remote_server": [.fr: "Serveur Distant", .en: "Remote Server", .es: "Servidor Remoto", .de: "Entfernter Server"],
            "auth": [.fr: "Authentification", .en: "Authentication", .es: "Autenticación", .de: "Authentifizierung"],
            "options_section": [.fr: "Dossiers Initiaux & Options", .en: "Initial Folders & Options", .es: "Carpetas Iniciales y Opciones", .de: "Startordner & Optionen"],
            "profile_name": [.fr: "Nom du profil :", .en: "Profile Name:", .es: "Nombre del perfil:", .de: "Profilname:"],
            "host_ip": [.fr: "Hôte / IP :", .en: "Host / IP:", .es: "Host / IP:", .de: "Host / IP:"],
            "port": [.fr: "Port :", .en: "Port:", .es: "Puerto:", .de: "Port:"],
            "jump_host": [.fr: "Serveur Rebond / Jump Host (optionnel) :", .en: "Jump Host / Bastion (optional):", .es: "Servidor Salto / Jump Host (opcional):", .de: "Jump-Host / Bastion (optional):"],
            "username": [.fr: "Nom d'utilisateur :", .en: "Username:", .es: "Usuario:", .de: "Benutzername:"],
            "method": [.fr: "Méthode :", .en: "Method:", .es: "Método:", .de: "Methode:"],
            "password": [.fr: "Mot de passe :", .en: "Password:", .es: "Contraseña:", .de: "Passwort:"],
            "remember_keychain": [.fr: "Mémoriser le mot de passe dans le Trousseau macOS", .en: "Save password in macOS Keychain", .es: "Guardar contraseña en el Llavero de macOS", .de: "Passwort im macOS-Schlüsselbund sichern"],
            "subtitle": [.fr: "Client SSH, SFTP double volet, Console interactive & Tunnels SOCKS5", .en: "SSH Client, Dual-Pane SFTP, Interactive Console & SOCKS5 Tunnels", .es: "Cliente SSH, SFTP doble panel, Consola interactiva y Túneles SOCKS5", .de: "SSH-Client, Dual-Pane SFTP, Interaktive Konsole & SOCKS5-Tunnel"],
            "welcome_title": [.fr: "Bienvenue dans MacVise", .en: "Welcome to MacVise", .es: "Bienvenido a MacVise", .de: "Willkommen bei MacVise"],
            "welcome_sub": [.fr: "Configurons ton application en 3 étapes rapides", .en: "Let's set up your app in 3 quick steps", .es: "Configuremos tu aplicación en 3 pasos rápidos", .de: "Richten wir deine App in 3 schnellen Schritten ein"],
            "step_lang": [.fr: "1. Langue", .en: "1. Language", .es: "1. Idioma", .de: "1. Sprache"],
            "step_theme": [.fr: "2. Thème", .en: "2. Theme", .es: "2. Tema", .de: "2. Design"],
            "step_servers": [.fr: "3. Serveurs", .en: "3. Servers", .es: "3. Servidores", .de: "3. Server"],
            "next": [.fr: "Suivant", .en: "Next", .es: "Siguiente", .de: "Weiter"],
            "back": [.fr: "Retour", .en: "Back", .es: "Atrás", .de: "Zurück"],
            "finish": [.fr: "Commencer avec MacVise", .en: "Start Using MacVise", .es: "Empezar con MacVise", .de: "Mit MacVise starten"],
            "skip": [.fr: "Passer", .en: "Skip", .es: "Omitir", .de: "Überspringen"],
            "close": [.fr: "Fermer", .en: "Close", .es: "Cerrar", .de: "Schließen"],
            "language_label": [.fr: "Langue de l'interface :", .en: "Interface Language:", .es: "Idioma de la interfaz:", .de: "Sprache der Oberfläche:"],
            "appearance_label": [.fr: "Apparence de la fenêtre :", .en: "Window Appearance:", .es: "Apariencia de la ventana:", .de: "Fenster-Erscheinungsbild:"],
            "terminal_theme_label": [.fr: "Thème de couleurs (Interface & Console) :", .en: "Color Theme (App & Console):", .es: "Tema de colores (App y Consola):", .de: "Farbdesign (App & Konsole):"],
            "apply_theme_whole_app": [.fr: "Appliquer le thème à tout le logiciel", .en: "Apply theme to entire app", .es: "Aplicar tema a toda la aplicación", .de: "Design auf gesamte App anwenden"],
            "font_size_label": [.fr: "Taille de police du terminal :", .en: "Terminal Font Size:", .es: "Tamaño de fuente del terminal:", .de: "Terminal-Schriftgröße:"],
            "reopen_wizard": [.fr: "Relancer l'assistant de bienvenue", .en: "Relaunch Setup Assistant", .es: "Volver a abrir el asistente", .de: "Einrichtungsassistent erneut starten"]
        ]
        return table[key]?[lang] ?? table[key]?[.fr] ?? key
    }
}
