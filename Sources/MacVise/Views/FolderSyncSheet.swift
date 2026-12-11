import AppKit
import SwiftUI

/// Dialogue de synchronisation de dossiers miroir (Local ↔ Distant)
public struct FolderSyncSheet: View {
    @ObservedObject var syncManager: FolderSyncManager
    let localDir: String
    let remoteDir: String
    let remoteFS: RealRemoteFileSystem
    let onRefreshLocal: () -> Void
    let onClose: () -> Void

    public init(
        syncManager: FolderSyncManager,
        localDir: String,
        remoteDir: String,
        remoteFS: RealRemoteFileSystem,
        onRefreshLocal: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.syncManager = syncManager
        self.localDir = localDir
        self.remoteDir = remoteDir
        self.remoteFS = remoteFS
        self.onRefreshLocal = onRefreshLocal
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 30))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Synchronisation de Dossiers (Miroir rsync)")
                        .font(.headline)
                    Text("Compare et synchronise rapidement ton dossier local avec le serveur.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Dossier Local :").font(.caption).fontWeight(.semibold).frame(width: 110, alignment: .leading)
                    Text(localDir).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Text("Dossier Distant :").font(.caption).fontWeight(.semibold).frame(width: 110, alignment: .leading)
                    Text(remoteDir).font(.system(.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                }

                Picker("Sens :", selection: $syncManager.direction) {
                    ForEach(SyncDirection.allCases, id: \.self) { dir in
                        Text(dir.rawValue).tag(dir)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.top, 4)

                if syncManager.direction != .bidirectional {
                    Toggle("Mode miroir strict : supprimer dans la destination les fichiers absents de la source (--delete)", isOn: $syncManager.deleteExtraFiles)
                        .font(.caption)
                }
            }
            .padding(10)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)

            // Journal / Aperçu des changements
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Aperçu / Journal rsync")
                        .font(.caption)
                        .fontWeight(.semibold)
                    Spacer()
                    if syncManager.isRunning {
                        ProgressView().controlSize(.small)
                    }
                }
                ScrollView {
                    if syncManager.outputLines.isEmpty {
                        Text("Clique sur « Prévisualiser » pour voir les fichiers modifiés sans rien toucher, ou sur « Synchroniser maintenant ».")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(syncManager.outputLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(line.contains("*deleting") ? .red : (line.hasPrefix(">") || line.hasPrefix("<") ? .green : .primary))
                            }
                        }
                        .padding(8)
                    }
                }
                .frame(height: 170)
                .background(Color(NSColor.textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                .cornerRadius(6)
            }

            if !syncManager.summaryText.isEmpty {
                Text(syncManager.summaryText)
                    .font(.caption)
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack {
                Button("Fermer") {
                    onClose()
                }
                .disabled(syncManager.isRunning)

                Spacer()

                Button("Prévisualiser (Dry-run)") {
                    Task {
                        await syncManager.runSync(localDir: localDir, remoteDir: remoteDir, remoteFS: remoteFS, dryRun: true)
                    }
                }
                .disabled(syncManager.isRunning)

                Button("Synchroniser maintenant") {
                    Task {
                        await syncManager.runSync(localDir: localDir, remoteDir: remoteDir, remoteFS: remoteFS, dryRun: false)
                        onRefreshLocal()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(syncManager.isRunning)
            }
        }
        .padding(18)
        .frame(width: 580)
    }
}
