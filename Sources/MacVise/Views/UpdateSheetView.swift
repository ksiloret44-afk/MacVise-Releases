import AppKit
import SwiftUI

/// Fenêtre de mise à jour automatique / manuelle via GitHub Releases
public struct UpdateSheetView: View {
    @ObservedObject var updater: UpdateManager

    public init(updater: UpdateManager) {
        self.updater = updater
    }

    public var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 32))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mises à jour MacVise")
                        .font(.headline)
                    Text("Version installée : v\(updater.currentVersion)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            Group {
                switch updater.state {
                case .idle, .checking:
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Recherche d'une nouvelle version sur GitHub…")
                            .font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 80)

                case .upToDate(let ver):
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 36))
                            .foregroundColor(.green)
                        Text("MacVise v\(ver) est déjà à jour !")
                            .font(.headline)
                        Text("Tu disposes de la toute dernière version.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 90)

                case .available(let version, let notes):
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nouvelle version disponible : MacVise v\(version) 🎉")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        ScrollView {
                            Text(notes)
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 110)
                        .background(Color(NSColor.textBackgroundColor))
                        .cornerRadius(6)
                    }

                case .downloading(let version, let progress, let dlMB, let totalMB):
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Mise à jour automatique vers MacVise v\(version)…")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        ProgressView(value: progress)
                        HStack {
                            Text(String(format: "%.1f Mo / %.1f Mo", dlMB, max(dlMB, totalMB)))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(Int(progress * 100)) %")
                                .font(.system(.caption, design: .monospaced))
                                .fontWeight(.semibold)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 85)

                case .installing(let version):
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Installation de MacVise v\(version) et redémarrage…")
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                    .frame(maxWidth: .infinity, minHeight: 85)

                case .error(let msg):
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.orange)
                        Text(msg)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 85)
                }
            }

            Divider()

            HStack {
                if case .available = updater.state {
                    Button("Plus tard") {
                        updater.cancel()
                    }
                    Spacer()
                    Button("Installer et relancer") {
                        updater.startDownloadAndInstall()
                    }
                    .buttonStyle(.borderedProminent)
                } else if case .downloading = updater.state {
                    Spacer()
                    Button("Annuler") {
                        updater.cancel()
                    }
                } else if case .installing = updater.state {
                    Spacer()
                } else {
                    Spacer()
                    Button("Fermer") {
                        updater.showingUpdateSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
