import AppKit
import SwiftUI

@MainActor
public final class QuickPreviewModel: ObservableObject {
    @Published public var isLoading: Bool = true
    @Published public var content: String = ""
    @Published public var errorMessage: String? = nil

    public init() {}

    public func load(item: FileItem, isRemote: Bool, remoteFS: RealRemoteFileSystem?) async {
        isLoading = true
        errorMessage = nil
        content = ""

        if isRemote, let rfs = remoteFS {
            let (text, err) = await rfs.readRemoteFilePreview(path: item.path, maxBytes: 65536)
            self.content = text
            self.errorMessage = err
        } else {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: item.path))
                let slice = data.prefix(65536)
                self.content = String(data: slice, encoding: .utf8)
                    ?? String(data: slice, encoding: .isoLatin1)
                    ?? "(Fichier binaire — aperçu texte indisponible)"
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }
}

/// Visionneuse rapide de fichier texte / config / log / JSON (local ou distant)
public struct QuickPreviewSheet: View {
    @StateObject private var model = QuickPreviewModel()
    let item: FileItem
    let isRemote: Bool
    let remoteFS: RealRemoteFileSystem?
    let onEditRemote: (() -> Void)?
    let onClose: () -> Void

    public init(
        item: FileItem,
        isRemote: Bool,
        remoteFS: RealRemoteFileSystem?,
        onEditRemote: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.item = item
        self.isRemote = isRemote
        self.remoteFS = remoteFS
        self.onEditRemote = onEditRemote
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "eye.fill")
                    .font(.title3)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.headline)
                    Text("\(item.path)  ·  \(item.formattedSize)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.content, forType: .string)
                    NSSound(named: NSSound.Name("Pop"))?.play()
                }) {
                    Label("Copier", systemImage: "doc.on.doc")
                }
                .controlSize(.small)
                .disabled(model.content.isEmpty)
            }
            .padding(14)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            if model.isLoading {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text("Chargement de l'aperçu…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            } else if let err = model.errorMessage {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundColor(.orange)
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(model.content.isEmpty ? "(Fichier vide)" : model.content)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(Color(NSColor.textBackgroundColor))
            }

            Divider()

            HStack {
                if item.size > 65536 {
                    Text("Aperçu limité aux 64 premiers Ko.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if isRemote, let edit = onEditRemote {
                    Button("Éditer sur Mac") {
                        onClose()
                        edit()
                    }
                }
                Button("Fermer") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .frame(width: 680, height: 480)
        .onAppear {
            Task {
                await model.load(item: item, isRemote: isRemote, remoteFS: remoteFS)
            }
        }
    }
}
