import AppKit
import SwiftUI

public class TunnelsUIState: ObservableObject {
    @Published public var newName: String = ""
    @Published public var newDirection: TunnelDirection = .c2s
    @Published public var newListenHost: String = "127.0.0.1"
    @Published public var newListenPort: String = "8080"
    @Published public var newTargetHost: String = "127.0.0.1"
    @Published public var newTargetPort: String = "80"

    public init() {}
}

public struct TunnelsView: View {
    @Binding var profile: SSHProfile
    @ObservedObject var tunnelManager: SSHTunnelManager
    @ObservedObject var uiState: TunnelsUIState
    let onSaveProfile: () -> Void

    public init(
        profile: Binding<SSHProfile>,
        tunnelManager: SSHTunnelManager,
        uiState: TunnelsUIState,
        onSaveProfile: @escaping () -> Void
    ) {
        self._profile = profile
        self.tunnelManager = tunnelManager
        self.uiState = uiState
        self.onSaveProfile = onSaveProfile
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // SECTION 1 : PROXY SOCKS5 (Onglet Services de Bitvise)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "network.badge.shield.half.filled")
                            .font(.title2)
                            .foregroundColor(.cyan)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Proxy SOCKS5 Dynamique (Services MacVise)")
                                .font(.headline)
                            Text("Route le trafic de ton navigateur ou de tes apps à travers ton serveur SSH (-D)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(tunnelManager.isSocksActive ? Color.green : Color.gray)
                                .frame(width: 9, height: 9)
                            Text(tunnelManager.socksStatus)
                                .font(.caption)
                                .fontWeight(.medium)
                        }
                    }

                    Divider()

                    HStack(spacing: 12) {
                        Text("Port local SOCKS5 :")
                            .font(.subheadline)
                        TextField("1080", text: Binding(
                            get: { String(profile.socksPort) },
                            set: { profile.socksPort = Int($0) ?? 1080 }
                        ))
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .frame(width: 90)
                        .disabled(tunnelManager.isSocksActive)

                        if tunnelManager.isSocksActive {
                            Button(action: { tunnelManager.stopSocks() }) {
                                Label("Arrêter SOCKS5", systemImage: "stop.circle.fill")
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)

                            Button(action: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("socks5://127.0.0.1:\(profile.socksPort)", forType: .string)
                            }) {
                                Label("Copier socks5://127.0.0.1:\(profile.socksPort)", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button(action: {
                                onSaveProfile()
                                tunnelManager.startSocks(port: profile.socksPort)
                            }) {
                                Label("Démarrer Proxy SOCKS5", systemImage: "play.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        Spacer()
                    }
                }
                .padding(14)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)

                // SECTION 2 : REDIRECTIONS DE PORTS C2S / S2C
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "arrow.left.arrow.right.square.fill")
                            .font(.title2)
                            .foregroundColor(.purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Redirections de Ports — C2S (-L) & S2C (-R)")
                                .font(.headline)
                            Text("Accède à des services privés du serveur (Emby, MySQL, Docker, panels web) en local sur ton Mac")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }

                    Divider()

                    // Formulaire d'ajout rapide d'une règle
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Nom (ex: Emby / MySQL)", text: $uiState.newName)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 170)

                            Picker("", selection: $uiState.newDirection) {
                                ForEach(TunnelDirection.allCases, id: \.self) { dir in
                                    Text(dir.rawValue).tag(dir)
                                }
                            }
                            .frame(width: 195)

                            TextField("Port écoute", text: $uiState.newListenPort)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 80)

                            Text("→")
                                .foregroundColor(.secondary)

                            TextField("Hôte cible", text: $uiState.newTargetHost)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 110)

                            Text(":")
                            TextField("Port cible", text: $uiState.newTargetPort)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 80)

                            Button(action: addRule) {
                                Label("Ajouter", systemImage: "plus.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        // Pré-réglages rapides
                        HStack(spacing: 8) {
                            Text("Raccourcis :")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button("Web 8080→80") {
                                applyPreset(name: "Web HTTP", lPort: "8080", tPort: "80")
                            }.controlSize(.mini)
                            Button("MySQL 3306") {
                                applyPreset(name: "MySQL", lPort: "3306", tPort: "3306")
                            }.controlSize(.mini)
                            Button("Emby 8096") {
                                applyPreset(name: "Emby Server", lPort: "8096", tPort: "8096")
                            }.controlSize(.mini)
                            Button("Portainer 9000") {
                                applyPreset(name: "Portainer", lPort: "9000", tPort: "9000")
                            }.controlSize(.mini)
                        }
                    }

                    Divider()

                    if profile.portForwards.isEmpty {
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                                    .font(.title)
                                    .foregroundColor(.secondary)
                                Text("Aucune règle de port forwarding configurée pour ce serveur.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 20)
                            Spacer()
                        }
                    } else {
                        ForEach(profile.portForwards) { rule in
                            let isActive = tunnelManager.activeRuleIds.contains(rule.id)
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(isActive ? Color.green : Color.gray)
                                    .frame(width: 8, height: 8)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.name)
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                    Text("\(rule.direction.rawValue)  •  \(rule.listenHost):\(rule.listenPort) ➔ \(rule.targetHost):\(rule.targetPort)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                if isActive {
                                    Button("Arrêter") {
                                        tunnelManager.stopRule(id: rule.id)
                                    }
                                    .controlSize(.small)
                                    .tint(.red)
                                } else {
                                    Button("Démarrer") {
                                        tunnelManager.startRule(rule)
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderedProminent)
                                }

                                Button(role: .destructive) {
                                    tunnelManager.stopRule(id: rule.id)
                                    profile.portForwards.removeAll { $0.id == rule.id }
                                    onSaveProfile()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            .padding(8)
                            .background(Color(NSColor.textBackgroundColor))
                            .cornerRadius(6)
                        }
                    }
                }
                .padding(14)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(8)
            }
            .padding(16)
        }
    }

    private func applyPreset(name: String, lPort: String, tPort: String) {
        uiState.newName = name
        uiState.newDirection = .c2s
        uiState.newListenHost = "127.0.0.1"
        uiState.newListenPort = lPort
        uiState.newTargetHost = "127.0.0.1"
        uiState.newTargetPort = tPort
    }

    private func addRule() {
        guard let lPort = Int(uiState.newListenPort),
              let tPort = Int(uiState.newTargetPort) else { return }
        let title = uiState.newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Tunnel \(lPort)→\(tPort)"
            : uiState.newName
        let rule = PortForwardRule(
            name: title,
            direction: uiState.newDirection,
            listenHost: uiState.newListenHost.isEmpty ? "127.0.0.1" : uiState.newListenHost,
            listenPort: lPort,
            targetHost: uiState.newTargetHost.isEmpty ? "127.0.0.1" : uiState.newTargetHost,
            targetPort: tPort
        )
        profile.portForwards.append(rule)
        uiState.newName = ""
        onSaveProfile()
    }
}
