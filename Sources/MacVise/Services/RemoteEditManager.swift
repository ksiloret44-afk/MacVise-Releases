import AppKit
import Foundation

/// Gère l'édition directe de fichiers distants (téléchargement temp + ouverture Mac + auto-upload à chaque Cmd+S)
@MainActor
public final class RemoteEditManager: ObservableObject {
    public struct WatchedFile: Identifiable {
        public let id = UUID()
        public let remotePath: String
        public let localURL: URL
        public var lastModified: Date
    }

    @Published public private(set) var activeEdits: [WatchedFile] = []
    private var timer: Timer?
    private weak var remoteFS: RealRemoteFileSystem?

    public init() {}

    public func attach(remoteFS: RealRemoteFileSystem) {
        self.remoteFS = remoteFS
    }

    private static let blockedExtensions: Set<String> = [
        "command", "sh", "bash", "zsh", "app", "scpt", "applescript", "js", "jse",
        "bat", "cmd", "exe", "com", "msi", "ps1", "vbs", "pkg", "dmg", "jar",
        "py", "rb", "pl", "workflow", "action", "tool", "bin", "run"
    ]

    public func editRemoteFile(_ item: FileItem) async {
        guard let remote = remoteFS, remote.isConnected, !item.isDirectory else { return }
        let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
        if Self.blockedExtensions.contains(ext) {
            remote.onLog?("[Sécurité] Ouverture externe bloquée pour l'exécutable/script .\(ext) (\(item.name)). Utilisez l'éditeur de code intégré.")
            return
        }

        let editDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macvise_edit", isDirectory: true)
            .appendingPathComponent(UUID().uuidString.prefix(8).description, isDirectory: true)
        try? FileManager.default.createDirectory(at: editDir, withIntermediateDirectories: true)
        let localURL = editDir.appendingPathComponent(item.name)

        remote.onLog?("[Édition] Téléchargement de \(item.name) pour édition...")
        let (ok, err) = await remote.transferFile(
            sourcePath: item.path,
            destinationPath: localURL.path,
            direction: .download,
            isDirectory: false
        )

        guard ok else {
            remote.onLog?("[Édition Erreur] Impossible d'ouvrir \(item.name) : \(err ?? "")")
            return
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path)
        let modDate = (attrs?[.modificationDate] as? Date) ?? Date()

        let watched = WatchedFile(remotePath: item.path, localURL: localURL, lastModified: modDate)
        activeEdits.append(watched)
        startWatchingIfNeeded()

        NSWorkspace.shared.open(localURL)
        remote.onLog?("[Édition] \(item.name) ouvert ! Chaque sauvegarde (Cmd+S) sera renvoyée automatiquement sur le serveur.")
    }

    public func stopAll() {
        timer?.invalidate()
        timer = nil
        for item in activeEdits {
            try? FileManager.default.removeItem(at: item.localURL.deletingLastPathComponent())
        }
        activeEdits.removeAll()
    }

    private func startWatchingIfNeeded() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkForChanges()
            }
        }
    }

    private func checkForChanges() async {
        guard let remote = remoteFS, remote.isConnected else {
            stopAll()
            return
        }

        for idx in activeEdits.indices {
            let entry = activeEdits[idx]
            guard FileManager.default.fileExists(atPath: entry.localURL.path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: entry.localURL.path),
                  let newDate = attrs[.modificationDate] as? Date else {
                continue
            }

            if newDate > entry.lastModified {
                activeEdits[idx].lastModified = newDate
                let filename = entry.localURL.lastPathComponent
                remote.onLog?("[Édition Auto] Modification détectée sur \(filename), envoi vers \(entry.remotePath)...")
                let (ok, err) = await remote.transferFile(
                    sourcePath: entry.localURL.path,
                    destinationPath: entry.remotePath,
                    direction: .upload,
                    isDirectory: false
                )
                if ok {
                    remote.onLog?("[Édition Auto] ✅ \(filename) mis à jour sur le serveur !")
                    await remote.refresh()
                } else {
                    remote.onLog?("[Édition Auto Erreur] \(err ?? "échec")")
                }
            }
        }
    }
}
