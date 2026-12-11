import AppKit
import SwiftUI

/// Panneau Réglages / Options (Langue, Apparence, Thèmes Terminal, Taille police, Conflits SFTP, Relancer l'assistant)
public struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @StateObject private var versionTaps = SecretTapCounter(required: 5)
    let onApplyTerminalSettings: () -> Void
    let onRelaunchOnboarding: () -> Void
    let onShowAbout: () -> Void
    let onClose: () -> Void

    public init(
        settings: AppSettings,
        onApplyTerminalSettings: @escaping () -> Void,
        onRelaunchOnboarding: @escaping () -> Void,
        onShowAbout: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.settings = settings
        self.onApplyTerminalSettings = onApplyTerminalSettings
        self.onRelaunchOnboarding = onRelaunchOnboarding
        self.onShowAbout = onShowAbout
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "gearshape.2.fill")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacVise — \(settings.t("settings"))")
                        .font(.headline)
                    Text("Langue, Thèmes, Apparence & Préférences SFTP/SSH")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. Langue & Apparence
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(settings.t("language_label"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Picker("", selection: $settings.language) {
                                ForEach(AppLanguage.allCases, id: \.self) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .frame(width: 180)
                        }

                        HStack {
                            Text(settings.t("appearance_label"))
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Picker("", selection: $settings.appearance) {
                                ForEach(AppAppearance.allCases, id: \.self) { app in
                                    Text(app.label(lang: settings.language)).tag(app)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 260)
                        }
                    }
                    .padding(12)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)

                    // 2. Thèmes du Terminal SSH (disponibles directement dans les options !)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(settings.t("terminal_theme_label"))
                            .font(.subheadline)
                            .fontWeight(.semibold)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(settings.visibleTerminalThemes, id: \.self) { theme in
                                let isSelected = (settings.terminalTheme == theme)
                                Button(action: {
                                    settings.terminalTheme = theme
                                    onApplyTerminalSettings()
                                }) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(theme.rawValue)
                                                .font(.caption)
                                                .fontWeight(.semibold)
                                            Spacer()
                                            if isSelected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundColor(.accentColor)
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("root@server:~# htop")
                                            Text("Ubuntu 24.04 LTS — OK")
                                        }
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(Color(nsColor: theme.fgColor))
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color(nsColor: theme.bgColor))
                                        .cornerRadius(4)
                                    }
                                    .padding(8)
                                    .background(Color(NSColor.textBackgroundColor))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(isSelected ? Color.accentColor : Color.gray.opacity(0.3), lineWidth: isSelected ? 2 : 1)
                                    )
                                    .cornerRadius(7)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle(settings.t("apply_theme_whole_app"), isOn: $settings.applyThemeToWholeApp)
                            .font(.caption)
                            .padding(.top, 2)

                        HStack {
                            Text(settings.t("font_size_label"))
                                .font(.caption)
                            Slider(value: $settings.terminalFontSize, in: 10...22, step: 1)
                                .onChange(of: settings.terminalFontSize) { _ in
                                    onApplyTerminalSettings()
                                }
                            Text("\(Int(settings.terminalFontSize)) pt")
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 40)
                        }
                    }
                    .padding(12)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)

                    // 3. Transferts SFTP par défaut & Assistant
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Conflit de fichier SFTP par défaut :")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Spacer()
                            Picker("", selection: $settings.defaultConflictPolicy) {
                                ForEach(ConflictPolicy.allCases, id: \.self) { pol in
                                    Text(pol.rawValue).tag(pol)
                                }
                            }
                            .frame(width: 180)
                        }

                        Divider()

                        HStack {
                            Toggle("Installer automatiquement les mises à jour au lancement", isOn: $settings.autoUpdateEnabled)
                                .font(.caption)
                            Spacer()
                            Button("Vérifier maintenant") {
                                onClose()
                                Task { await UpdateManager.shared.checkForUpdates(automatic: false) }
                            }
                            .controlSize(.small)
                        }

                        Divider()

                        HStack {
                            Text("CLI d'automatisation (macvise exec / upload / sync) :")
                                .font(.caption)
                            Spacer()
                            Button("Copier commande install CLI") {
                                let cliPath = (Bundle.main.bundlePath as NSString).appendingPathComponent("Contents/MacOS/macvise-cli")
                                let cmd = "sudo ln -sf '\(cliPath)' /usr/local/bin/macvise && macvise help"
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(cmd, forType: .string)
                                NSSound(named: NSSound.Name("Pop"))?.play()
                            }
                            .controlSize(.small)
                        }

                        Divider()

                        HStack {
                            Button(action: {
                                onClose()
                                onRelaunchOnboarding()
                            }) {
                                Label(settings.t("reopen_wizard"), systemImage: "wand.and.stars")
                            }
                            Spacer()
                            Button(action: {
                                onClose()
                                onShowAbout()
                            }) {
                                Label("À propos de MacVise", systemImage: "info.circle")
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                }
                .padding(16)
            }

            Divider()

            HStack {
                Text(settings.secretThemesUnlocked ? "MacVise v\(UpdateManager.shared.currentVersion) · 🔓 Thèmes secrets débloqués" : "MacVise v\(UpdateManager.shared.currentVersion)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(settings.secretThemesUnlocked ? .pink : .secondary)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // Easter Egg #2 : 5 clics rapides sur la version -> thèmes Cyberpunk Neon & Retro CRT
                        if versionTaps.tap() && !settings.secretThemesUnlocked {
                            settings.secretThemesUnlocked = true
                            NSSound(named: NSSound.Name("Purr"))?.play()
                        }
                    }
                Spacer()
                Button(settings.t("close")) {
                    onApplyTerminalSettings()
                    onClose()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .frame(width: 560, height: 550)
        .tint(settings.applyThemeToWholeApp ? settings.terminalTheme.accentSwiftUIColor : nil)
        .accentColor(settings.applyThemeToWholeApp ? settings.terminalTheme.accentSwiftUIColor : nil)
    }
}
