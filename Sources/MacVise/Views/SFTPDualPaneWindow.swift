import Foundation
import SwiftUI

public class SFTPWindowState: ObservableObject {
    @Published public var showingBottomPanel: Bool = true
    @Published public var selectedBottomTab: Int = 0 // 0 = Transferts, 1 = Console SSH, 2 = Journal SFTP
    @Published public var localListState = FileListState()
    @Published public var remoteListState = FileListState()
    @Published public var previewTarget: (item: FileItem, isRemote: Bool)? = nil
    @Published public var showingQuickPreview: Bool = false
    @Published public var codeEditorItem: FileItem? = nil
    @Published public var showingCodeEditor: Bool = false
    @Published public var codeEditorState = CodeEditorState()

    // Easter Egg #3 : 5 clics rapides sur l'onglet "Transferts"
    public var onSecretSnake: (() -> Void)?
    private var transferTapCount = 0
    private var lastTransferTap = Date.distantPast

    public init() {}

    public func registerTransferTabTap() {
        let now = Date()
        if now.timeIntervalSince(lastTransferTap) > 3.0 { transferTapCount = 0 }
        lastTransferTap = now
        transferTapCount += 1
        if transferTapCount >= 5 {
            transferTapCount = 0
            onSecretSnake?()
        }
    }
}

public struct SFTPDualPaneWindow: View {
    @Binding var profile: SSHProfile
    @ObservedObject var localFS: LocalFileSystem
    @ObservedObject var remoteFS: RealRemoteFileSystem
    @ObservedObject var queueManager: TransferQueueManager
    @ObservedObject var terminalManager: MultiTerminalManager
    @ObservedObject var editManager: RemoteEditManager
    @ObservedObject var consoleState: ConsoleState
    @ObservedObject var windowState: SFTPWindowState
    let onSaveProfile: () -> Void
    let onOpenFolderInTerminal: (String) -> Void

    public init(
        profile: Binding<SSHProfile>,
        localFS: LocalFileSystem,
        remoteFS: RealRemoteFileSystem,
        queueManager: TransferQueueManager,
        terminalManager: MultiTerminalManager,
        editManager: RemoteEditManager,
        consoleState: ConsoleState,
        windowState: SFTPWindowState,
        onSaveProfile: @escaping () -> Void,
        onOpenFolderInTerminal: @escaping (String) -> Void
    ) {
        self._profile = profile
        self.localFS = localFS
        self.remoteFS = remoteFS
        self.queueManager = queueManager
        self.terminalManager = terminalManager
        self.editManager = editManager
        self.consoleState = consoleState
        self.windowState = windowState
        self.onSaveProfile = onSaveProfile
        self.onOpenFolderInTerminal = onOpenFolderInTerminal
    }

    public var body: some View {
        VSplitView {
            // Zone Supérieure : Les Deux Volets Côte-à-Côte
            HSplitView {
                // Volet Gauche : Local (Mac)
                FileListView(
                    title: "Local (Ce Mac)",
                    isRemote: false,
                    currentPath: $localFS.currentPath,
                    items: localFS.items,
                    isLoading: false,
                    canGoBack: localFS.canGoBack,
                    canGoForward: localFS.canGoForward,
                    bookmarks: [
                        FileManager.default.homeDirectoryForCurrentUser.path,
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path,
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path,
                        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents").path
                    ],
                    state: windowState.localListState,
                    onNavigate: { localFS.navigateTo(path: $0) },
                    onGoBack: { localFS.goBack() },
                    onGoForward: { localFS.goForward() },
                    onNavigateUp: { localFS.navigateUp() },
                    onNavigateHome: { localFS.navigateHome() },
                    onRefresh: { localFS.refresh() },
                    onActionTransfer: { selectedItems in
                        for item in selectedItems {
                            queueManager.queueTransfer(
                                source: item,
                                destinationDir: remoteFS.currentPath,
                                direction: .upload
                            )
                        }
                    },
                    onDropFinderURLs: nil,
                    onDropCrossPanePayload: { remoteSrcPath in
                        // Glissé-déposé depuis le volet Distant -> Téléchargement en Local !
                        if let remoteItem = remoteFS.items.first(where: { $0.path == remoteSrcPath }) {
                            queueManager.queueTransfer(
                                source: remoteItem,
                                destinationDir: localFS.currentPath,
                                direction: .download
                            )
                        }
                    },
                    onEditRemoteFile: nil,
                    onOpenInTerminal: nil,
                    onDelete: { itemsToDelete in
                        _ = localFS.deleteMultiple(items: itemsToDelete)
                    },
                    onRename: { _ = localFS.rename(item: $0, to: $1) },
                    onCreateFolder: { _ = localFS.createDirectory(named: $0) },
                    onCreateFile: { _ = localFS.createEmptyFile(named: $0) },
                    onAddBookmark: nil,
                    onPaste: { item, isCut in
                        _ = localFS.paste(item: item, isCut: isCut)
                    },
                    onChangePermissions: nil,
                    onCalculateFolderSize: nil,
                    onPreviewFile: { item in
                        windowState.previewTarget = (item, false)
                        windowState.showingQuickPreview = true
                    },
                    onCompressItems: { itemsToZip, archiveName in
                        _ = localFS.compressItems(itemsToZip, archiveName: archiveName)
                    },
                    onExtractArchive: { item in
                        _ = localFS.extractArchive(item)
                    },
                    onToggleHidden: {
                        localFS.showHiddenFiles.toggle()
                        localFS.refresh()
                    },
                    showHidden: localFS.showHiddenFiles
                )
                .frame(minWidth: 350)

                // Volet Droit : Distant (Serveur SFTP)
                FileListView(
                    title: "Distant (Serveur SFTP)",
                    isRemote: true,
                    currentPath: $remoteFS.currentPath,
                    items: remoteFS.items,
                    isLoading: remoteFS.isLoading,
                    canGoBack: remoteFS.canGoBack,
                    canGoForward: remoteFS.canGoForward,
                    bookmarks: profile.remoteBookmarks,
                    state: windowState.remoteListState,
                    onNavigate: { path in
                        Task { await remoteFS.navigateTo(path: path) }
                    },
                    onGoBack: {
                        Task { await remoteFS.goBack() }
                    },
                    onGoForward: {
                        Task { await remoteFS.goForward() }
                    },
                    onNavigateUp: {
                        Task { await remoteFS.navigateUp() }
                    },
                    onNavigateHome: {
                        Task { await remoteFS.navigateHome() }
                    },
                    onRefresh: {
                        Task { await remoteFS.refresh() }
                    },
                    onActionTransfer: { selectedItems in
                        for item in selectedItems {
                            queueManager.queueTransfer(
                                source: item,
                                destinationDir: localFS.currentPath,
                                direction: .download
                            )
                        }
                    },
                    onDropFinderURLs: { urls in
                        // Glissé-déposé depuis le Finder macOS -> Upload direct vers le serveur !
                        for url in urls {
                            let attrs = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
                            let isDir = (attrs[.type] as? FileAttributeType) == .typeDirectory
                            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                            let droppedItem = FileItem(
                                name: url.lastPathComponent,
                                path: url.path,
                                isDirectory: isDir,
                                size: size
                            )
                            queueManager.queueTransfer(
                                source: droppedItem,
                                destinationDir: remoteFS.currentPath,
                                direction: .upload
                            )
                        }
                    },
                    onDropCrossPanePayload: { localSrcPath in
                        // Glissé-déposé depuis le volet Local -> Upload direct !
                        if let localItem = localFS.items.first(where: { $0.path == localSrcPath }) {
                            queueManager.queueTransfer(
                                source: localItem,
                                destinationDir: remoteFS.currentPath,
                                direction: .upload
                            )
                        }
                    },
                    onEditRemoteFile: { item in
                        Task { await editManager.editRemoteFile(item) }
                    },
                    onEditInBuiltInEditor: { item in
                        windowState.codeEditorItem = item
                        windowState.showingCodeEditor = true
                    },
                    onOpenInTerminal: { remoteDir in
                        onOpenFolderInTerminal(remoteDir)
                    },
                    onDelete: { itemsToDelete in
                        Task { _ = await remoteFS.deleteMultiple(items: itemsToDelete) }
                    },
                    onRename: { item, newName in
                        Task { _ = await remoteFS.rename(item: item, to: newName) }
                    },
                    onCreateFolder: { name in
                        Task { _ = await remoteFS.createDirectory(named: name) }
                    },
                    onCreateFile: { name in
                        Task { _ = await remoteFS.createEmptyFile(named: name) }
                    },
                    onDuplicate: { item in
                        Task { _ = await remoteFS.duplicate(item: item) }
                    },
                    onCreateSymlink: { target, linkName in
                        Task { _ = await remoteFS.createSymlink(target: target, linkName: linkName) }
                    },
                    onAddBookmark: { path in
                        if !profile.remoteBookmarks.contains(path) {
                            profile.remoteBookmarks.append(path)
                            onSaveProfile()
                        }
                    },
                    onRemoveBookmark: { path in
                        profile.remoteBookmarks.removeAll { $0 == path }
                        onSaveProfile()
                    },
                    onPaste: { item, isCut in
                        Task { _ = await remoteFS.paste(item: item, isCut: isCut) }
                    },
                    onChangePermissions: { item, octal, recursive in
                        Task { _ = await remoteFS.changePermissions(item: item, permissions: octal, recursive: recursive) }
                    },
                    onCalculateFolderSize: { item in
                        await remoteFS.calculateSize(item: item)
                    },
                    onPreviewFile: { item in
                        windowState.previewTarget = (item, true)
                        windowState.showingQuickPreview = true
                    },
                    onCompressItems: { itemsToZip, archiveName in
                        Task { _ = await remoteFS.compressItems(itemsToZip, archiveName: archiveName) }
                    },
                    onExtractArchive: { item in
                        Task { _ = await remoteFS.extractArchive(item) }
                    },
                    onToggleHidden: {
                        remoteFS.showHiddenFiles.toggle()
                        Task { await remoteFS.refresh() }
                    },
                    showHidden: remoteFS.showHiddenFiles
                )
                .frame(minWidth: 350)
            }
            .frame(minHeight: 260)

            // Zone Inférieure avec onglets : Transferts | Console SSH | Journal SFTP
            if windowState.showingBottomPanel {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button(action: {
                            windowState.selectedBottomTab = 0
                            windowState.registerTransferTabTap()
                        }) {
                            Label("Transferts (\(queueManager.tasks.count))", systemImage: "arrow.up.arrow.down.circle")
                                .font(.subheadline.weight(windowState.selectedBottomTab == 0 ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(windowState.selectedBottomTab == 0 ? Color.accentColor.opacity(0.22) : Color.clear)
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)

                        Button(action: { windowState.selectedBottomTab = 1 }) {
                            Label("Console SSH", systemImage: "terminal.fill")
                                .font(.subheadline.weight(windowState.selectedBottomTab == 1 ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(windowState.selectedBottomTab == 1 ? Color.accentColor.opacity(0.22) : Color.clear)
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)

                        Button(action: { windowState.selectedBottomTab = 2 }) {
                            Label("Journal SFTP", systemImage: "doc.plaintext")
                                .font(.subheadline.weight(windowState.selectedBottomTab == 2 ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(windowState.selectedBottomTab == 2 ? Color.accentColor.opacity(0.22) : Color.clear)
                                .cornerRadius(5)
                        }
                        .buttonStyle(.plain)

                        if !editManager.activeEdits.isEmpty {
                            Label("\(editManager.activeEdits.count) édition(s) auto-sync", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption2)
                                .foregroundColor(.green)
                                .padding(.leading, 6)
                        }

                        Spacer()

                        if windowState.selectedBottomTab == 0 {
                            Picker("Parallèle :", selection: $queueManager.maxConcurrentTransfers) {
                                Text("1×").tag(1)
                                Text("2×").tag(2)
                                Text("3×").tag(3)
                                Text("4×").tag(4)
                            }
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .frame(width: 110)
                            .help("Nombre de transferts simultanés")

                            Picker("Si existe :", selection: $queueManager.conflictPolicy) {
                                ForEach(ConflictPolicy.allCases, id: \.self) { pol in
                                    Text(pol.rawValue).tag(pol)
                                }
                            }
                            .pickerStyle(.menu)
                            .controlSize(.small)
                            .frame(width: 190)

                            Button("Nettoyer terminés") {
                                queueManager.clearCompleted()
                            }
                            .controlSize(.small)
                        } else if windowState.selectedBottomTab == 1 {
                            if let active = terminalManager.activeSession {
                                Button("Reconnecter") {
                                    active.reconnect()
                                }
                                .controlSize(.small)
                                Button("Terminal.app") {
                                    active.openExternalTerminal()
                                }
                                .controlSize(.small)
                            }
                        } else {
                            Button("Effacer") {
                                consoleState.clear()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(NSColor.windowBackgroundColor))
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(2)
                    .zIndex(1)

                    Divider()

                    if windowState.selectedBottomTab == 0 {
                        if queueManager.tasks.isEmpty {
                            VStack(spacing: 6) {
                                Spacer()
                                Image(systemName: "tray")
                                    .font(.largeTitle)
                                    .foregroundColor(.secondary)
                                Text("Aucun transfert en cours. Double-cliquez ou glissez-déposez des fichiers (même depuis le Finder !).")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(queueManager.tasks) { task in
                                HStack(spacing: 10) {
                                    Image(systemName: task.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                        .foregroundColor(task.direction == .upload ? .blue : .green)
                                        .font(.title2)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text((task.sourcePath as NSString).lastPathComponent)
                                            .font(.body)
                                            .fontWeight(.medium)
                                        Text("De: \(task.sourcePath) ➔ Vers: \(task.destinationPath)")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                        if let err = task.errorMessage, !err.isEmpty {
                                            Text(err)
                                                .font(.caption2)
                                                .foregroundColor(.red)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 2) {
                                        if task.status == .inProgress && task.transferredBytes == 0 {
                                            ProgressView()
                                                .progressViewStyle(.linear)
                                                .frame(width: 130)
                                        } else {
                                            ProgressView(value: task.progressFraction)
                                                .frame(width: 130)
                                        }
                                        HStack(spacing: 6) {
                                            Text(task.status == .inProgress && task.transferredBytes > 0 ? task.percentageText : task.status.rawValue)
                                                .font(.caption2)
                                                .foregroundColor(task.status == .failed ? .red : .secondary)
                                            Text(task.speed)
                                                .font(.caption2)
                                                .foregroundColor(.blue)
                                            if !task.eta.isEmpty {
                                                Text(task.eta)
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                    }

                                    if task.status == .inProgress || task.status == .pending {
                                        Button(action: { queueManager.cancelTask(id: task.id) }) {
                                            Image(systemName: "stop.circle")
                                                .foregroundColor(.orange)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Annuler ce transfert")
                                    } else if task.status == .failed || task.status == .cancelled {
                                        Button(action: { queueManager.retryTask(id: task.id) }) {
                                            Image(systemName: "arrow.clockwise.circle")
                                                .foregroundColor(.accentColor)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Réessayer")
                                    }

                                    Button(action: { queueManager.removeTask(id: task.id) }) {
                                        Image(systemName: "xmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    } else if windowState.selectedBottomTab == 1 {
                        if let active = terminalManager.activeSession {
                            SSHTerminalView(
                                session: active,
                                showHeader: false,
                                fontSize: terminalManager.fontSize,
                                theme: terminalManager.theme
                            )
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(consoleState.logEntries.enumerated()), id: \.offset) { _, log in
                                    Text(log)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(8)
                        }
                        .background(Color(NSColor.textBackgroundColor))
                    }
                }
                .frame(minHeight: 160, idealHeight: 220, maxHeight: 380)
            }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button(action: { windowState.showingBottomPanel.toggle() }) {
                    Label("Panneau inférieur", systemImage: "list.bullet.rectangle")
                }
            }
        }
        .sheet(isPresented: $windowState.showingQuickPreview) {
            if let target = windowState.previewTarget {
                QuickPreviewSheet(
                    item: target.item,
                    isRemote: target.isRemote,
                    remoteFS: target.isRemote ? remoteFS : nil,
                    onEditRemote: target.isRemote ? {
                        windowState.showingQuickPreview = false
                        windowState.codeEditorItem = target.item
                        windowState.showingCodeEditor = true
                    } : nil,
                    onClose: {
                        windowState.showingQuickPreview = false
                    }
                )
            }
        }
        .sheet(isPresented: $windowState.showingCodeEditor) {
            if let item = windowState.codeEditorItem {
                CodeEditorSheet(
                    remoteItem: item,
                    remoteFS: remoteFS,
                    editorState: windowState.codeEditorState,
                    onClose: {
                        windowState.showingCodeEditor = false
                    }
                )
            }
        }
    }
}
