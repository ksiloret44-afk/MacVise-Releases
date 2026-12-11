import AppKit
import SwiftUI

private struct ActiveWindowStateKey: FocusedValueKey {
    typealias Value = MainWindowState
}

extension FocusedValues {
    var activeWindowState: MainWindowState? {
        get { self[ActiveWindowStateKey.self] }
        set { self[ActiveWindowStateKey.self] = newValue }
    }
}

/// Chaque fenêtre MacVise possède sa propre session SSH indépendante (multi-serveurs simultanés via Cmd+N !)
private struct MacViseWindowHost: View {
    @StateObject private var appState = MainWindowState()
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let useTheme = settings.applyThemeToWholeApp
        let isLight = (settings.appearance == .light)
        MainWindow(state: appState)
            .frame(minWidth: 880, minHeight: 580)
            .background(useTheme ? settings.terminalTheme.appBackgroundTint(isLight: isLight) : Color.clear)
            .tint(useTheme ? settings.terminalTheme.accentSwiftUIColor : nil)
            .accentColor(useTheme ? settings.terminalTheme.accentSwiftUIColor : nil)
            .preferredColorScheme(settings.appearance.colorScheme)
            .focusedSceneValue(\.activeWindowState, appState)
            .onAppear {
                settings.applyAppAppearance()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    settings.applySystemMenuLocalization()
                }
                UpdateManager.shared.checkOnLaunchIfNeeded()
            }
    }
}

@main
struct MacViseApp: App {
    @FocusedValue(\.activeWindowState) private var activeWindowState
    @ObservedObject private var settings = AppSettings.shared

    init() {
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApplication.shared.applicationIconImage = iconImage
        }
    }

    var body: some Scene {
        WindowGroup("MacVise") {
            MacViseWindowHost()
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("À propos de MacVise") {
                    activeWindowState?.showingAbout = true
                }
                Button("Rechercher les mises à jour…") {
                    Task { await UpdateManager.shared.checkForUpdates(automatic: false) }
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("\(settings.t("settings"))...") {
                    activeWindowState?.showingSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)

                Button(settings.t("reopen_wizard")) {
                    activeWindowState?.showingOnboarding = true
                }
            }

            CommandMenu("Session") {
                Button(settings.t("tab_sftp")) {
                    activeWindowState?.activeTab = 0
                }
                .keyboardShortcut("1", modifiers: .command)

                Button(settings.t("tab_console")) {
                    activeWindowState?.activeTab = 1
                }
                .keyboardShortcut("2", modifiers: .command)

                Button(settings.t("tab_tunnels")) {
                    activeWindowState?.activeTab = 2
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("💬 \(settings.t("tab_chat"))") {
                    activeWindowState?.activeTab = 3
                }
                .keyboardShortcut("4", modifiers: .command)

                Divider()

                Button("Nouvel onglet Terminal SSH") {
                    if let st = activeWindowState, st.remoteFS.isConnected {
                        st.terminalManager.addTab()
                        st.activeTab = 1
                    }
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Actualiser les deux volets") {
                    if let st = activeWindowState {
                        st.localFS.refresh()
                        Task { await st.remoteFS.refresh() }
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button(settings.t("disconnect")) {
                    activeWindowState?.handleDisconnect()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }
        }
    }
}
