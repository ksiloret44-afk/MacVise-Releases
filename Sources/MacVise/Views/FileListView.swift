import AppKit
import SwiftUI
import UniformTypeIdentifiers

public class FileListState: ObservableObject {
    @Published public var selectedItemIds: Set<String> = []
    @Published public var sortOrder: [KeyPathComparator<FileItem>] = []
    @Published public var searchText: String = ""

    @Published public var showingNewFolderAlert = false
    @Published public var newFolderName = ""
    @Published public var showingNewFileAlert = false
    @Published public var newFileName = ""
    @Published public var showingRenameAlert = false
    @Published public var renameTargetItem: FileItem? = nil
    @Published public var newRenameName = ""
    @Published public var showingDeleteConfirm = false
    @Published public var deleteTargetItems: [FileItem] = []
    @Published public var showingSymlinkAlert = false
    @Published public var symlinkTargetPath = ""
    @Published public var symlinkLinkName = ""
    @Published public var showingZipAlert = false
    @Published public var zipArchiveName = ""
    @Published public var zipTargetItems: [FileItem] = []

    @Published public var pathInput: String = ""
    @Published public var isDropTargeted: Bool = false

    // Presse-papier interne façon Bitvise (Copier / Couper / Coller)
    @Published public var clipboardItem: FileItem? = nil
    @Published public var isCutOperation: Bool = false

    // Dialogue Propriétés
    @Published public var showingPropertiesSheet = false
    @Published public var propertiesTargetItem: FileItem? = nil

    public init() {}
}

public struct FileListView: View {
    let title: String
    let isRemote: Bool
    @Binding var currentPath: String
    let items: [FileItem]
    let isLoading: Bool
    let canGoBack: Bool
    let canGoForward: Bool
    let bookmarks: [String]
    let onNavigate: (String) -> Void
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    let onNavigateUp: () -> Void
    let onNavigateHome: () -> Void
    let onRefresh: () -> Void
    let onActionTransfer: ([FileItem]) -> Void
    let onDropFinderURLs: (([URL]) -> Void)?
    let onDropCrossPanePayload: ((String) -> Void)?
    let onEditRemoteFile: ((FileItem) -> Void)?
    let onEditInBuiltInEditor: ((FileItem) -> Void)?
    let onOpenInTerminal: ((String) -> Void)?
    let onDelete: ([FileItem]) -> Void
    let onRename: (FileItem, String) -> Void
    let onCreateFolder: (String) -> Void
    let onCreateFile: (String) -> Void
    let onDuplicate: ((FileItem) -> Void)?
    let onCreateSymlink: ((String, String) -> Void)?
    let onAddBookmark: ((String) -> Void)?
    let onRemoveBookmark: ((String) -> Void)?
    let onPaste: ((FileItem, Bool) -> Void)?
    let onChangePermissions: ((FileItem, String, Bool) -> Void)?
    let onCalculateFolderSize: ((FileItem) async -> String)?
    let onPreviewFile: ((FileItem) -> Void)?
    let onCompressItems: (([FileItem], String) -> Void)?
    let onExtractArchive: ((FileItem) -> Void)?
    let onToggleHidden: () -> Void
    let showHidden: Bool

    @ObservedObject var state: FileListState

    public init(
        title: String,
        isRemote: Bool,
        currentPath: Binding<String>,
        items: [FileItem],
        isLoading: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        bookmarks: [String] = [],
        state: FileListState,
        onNavigate: @escaping (String) -> Void,
        onGoBack: @escaping () -> Void = {},
        onGoForward: @escaping () -> Void = {},
        onNavigateUp: @escaping () -> Void,
        onNavigateHome: @escaping () -> Void = {},
        onRefresh: @escaping () -> Void,
        onActionTransfer: @escaping ([FileItem]) -> Void,
        onDropFinderURLs: (([URL]) -> Void)? = nil,
        onDropCrossPanePayload: ((String) -> Void)? = nil,
        onEditRemoteFile: ((FileItem) -> Void)? = nil,
        onEditInBuiltInEditor: ((FileItem) -> Void)? = nil,
        onOpenInTerminal: ((String) -> Void)? = nil,
        onDelete: @escaping ([FileItem]) -> Void,
        onRename: @escaping (FileItem, String) -> Void,
        onCreateFolder: @escaping (String) -> Void,
        onCreateFile: @escaping (String) -> Void = { _ in },
        onDuplicate: ((FileItem) -> Void)? = nil,
        onCreateSymlink: ((String, String) -> Void)? = nil,
        onAddBookmark: ((String) -> Void)? = nil,
        onRemoveBookmark: ((String) -> Void)? = nil,
        onPaste: ((FileItem, Bool) -> Void)? = nil,
        onChangePermissions: ((FileItem, String, Bool) -> Void)? = nil,
        onCalculateFolderSize: ((FileItem) async -> String)? = nil,
        onPreviewFile: ((FileItem) -> Void)? = nil,
        onCompressItems: (([FileItem], String) -> Void)? = nil,
        onExtractArchive: ((FileItem) -> Void)? = nil,
        onToggleHidden: @escaping () -> Void,
        showHidden: Bool
    ) {
        self.title = title
        self.isRemote = isRemote
        self._currentPath = currentPath
        self.items = items
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.bookmarks = bookmarks
        self.state = state
        self.onNavigate = onNavigate
        self.onGoBack = onGoBack
        self.onGoForward = onGoForward
        self.onNavigateUp = onNavigateUp
        self.onNavigateHome = onNavigateHome
        self.onRefresh = onRefresh
        self.onActionTransfer = onActionTransfer
        self.onDropFinderURLs = onDropFinderURLs
        self.onDropCrossPanePayload = onDropCrossPanePayload
        self.onEditRemoteFile = onEditRemoteFile
        self.onEditInBuiltInEditor = onEditInBuiltInEditor
        self.onOpenInTerminal = onOpenInTerminal
        self.onDelete = onDelete
        self.onRename = onRename
        self.onCreateFolder = onCreateFolder
        self.onCreateFile = onCreateFile
        self.onDuplicate = onDuplicate
        self.onCreateSymlink = onCreateSymlink
        self.onAddBookmark = onAddBookmark
        self.onRemoveBookmark = onRemoveBookmark
        self.onPaste = onPaste
        self.onChangePermissions = onChangePermissions
        self.onCalculateFolderSize = onCalculateFolderSize
        self.onPreviewFile = onPreviewFile
        self.onCompressItems = onCompressItems
        self.onExtractArchive = onExtractArchive
        self.onToggleHidden = onToggleHidden
        self.showHidden = showHidden
    }

    private var displayedItems: [FileItem] {
        var list = items
        let q = state.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(q) }
        }
        if !state.sortOrder.isEmpty {
            list.sort(using: state.sortOrder)
        }
        return list
    }

    private var selectedItems: [FileItem] {
        displayedItems.filter { state.selectedItemIds.contains($0.id) }
    }

    private func items(for ids: Set<FileItem.ID>) -> [FileItem] {
        displayedItems.filter { ids.contains($0.id) }
    }

    private func openOrTransfer(_ item: FileItem) {
        if item.isDirectory {
            onNavigate(item.path)
        } else {
            onActionTransfer([item])
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header Bitvise : Titre & barre d'outils complète
            HStack(spacing: 5) {
                Label(title, systemImage: isRemote ? "server.rack" : "internaldrive")
                    .font(.headline)
                    .foregroundColor(isRemote ? .purple : .blue)
                    .lineLimit(1)

                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.leading, 4)
                }

                Spacer()

                Button(action: onGoBack) {
                    Image(systemName: "chevron.left")
                }
                .disabled(!canGoBack)
                .help("Précédent")

                Button(action: onGoForward) {
                    Image(systemName: "chevron.right")
                }
                .disabled(!canGoForward)
                .help("Suivant")

                Button(action: onNavigateUp) {
                    Image(systemName: "arrow.up")
                }
                .help("Dossier parent (..)")

                Button(action: onNavigateHome) {
                    Image(systemName: "house")
                }
                .help("Dossier personnel (~)")

                if !bookmarks.isEmpty || onAddBookmark != nil {
                    Menu {
                        ForEach(bookmarks, id: \.self) { bm in
                            Button(bm) { onNavigate(bm) }
                        }
                        if onAddBookmark != nil {
                            Divider()
                            Button("Ajouter '\(currentPath)' aux favoris") {
                                onAddBookmark?(currentPath)
                            }
                        }
                    } label: {
                        Image(systemName: "star")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 24)
                    .help("Favoris de dossiers")
                }

                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Actualiser (Cmd+R)")

                Button(action: { state.showingNewFolderAlert = true }) {
                    Image(systemName: "folder.badge.plus")
                }
                .help("Nouveau dossier")

                Button(action: { state.showingNewFileAlert = true }) {
                    Image(systemName: "doc.badge.plus")
                }
                .help("Nouveau fichier vide")

                Button(action: onToggleHidden) {
                    Image(systemName: showHidden ? "eye.fill" : "eye.slash")
                }
                .help(showHidden ? "Masquer les fichiers cachés" : "Afficher les fichiers cachés")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(NSColor.controlBackgroundColor))

            Divider()

            // Barre d'adresse éditable + filtre rapide
            HStack(spacing: 6) {
                TextField("Chemin", text: $state.pathInput, onCommit: {
                    onNavigate(state.pathInput)
                })
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .font(.system(.caption, design: .monospaced))

                Button("Aller") {
                    onNavigate(state.pathInput)
                }
                .controlSize(.small)

                TextField("Filtrer...", text: $state.searchText)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.caption)
                    .frame(width: 110)
            }
            .padding(6)
            .background(Color(NSColor.textBackgroundColor))
            .onAppear {
                state.pathInput = currentPath
            }
            .onChange(of: currentPath) { newValue in
                state.pathInput = newValue
                state.selectedItemIds.removeAll()
            }

            // Barre de favoris de dossiers (Bookmarks en 1 clic)
            if !bookmarks.isEmpty || onAddBookmark != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if let addBm = onAddBookmark {
                            Button(action: { addBm(currentPath) }) {
                                HStack(spacing: 3) {
                                    Image(systemName: bookmarks.contains(currentPath) ? "star.fill" : "star")
                                        .foregroundColor(.yellow)
                                    Text("Épingler")
                                }
                                .font(.caption2)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14))
                                .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .help("Ajouter le dossier actuel aux favoris")
                        }

                        ForEach(bookmarks, id: \.self) { bm in
                            let label = bm == "/" ? "/" : ((bm as NSString).lastPathComponent.isEmpty ? bm : (bm as NSString).lastPathComponent)
                            Button(action: { onNavigate(bm) }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 9))
                                        .foregroundColor(bm == currentPath ? .white : .yellow)
                                    Text(label)
                                        .font(.system(.caption2, design: .monospaced))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(bm == currentPath ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                                .foregroundColor(bm == currentPath ? .white : .primary)
                                .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            .help(bm)
                            .contextMenu {
                                Button("Ouvrir \(bm)") { onNavigate(bm) }
                                if let removeBm = onRemoveBookmark {
                                    Button("Retirer des favoris", role: .destructive) { removeBm(bm) }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .background(Color(NSColor.windowBackgroundColor).opacity(0.75))
            }

            Divider()

            // Tableau de fichiers multi-sélection + tri + drag & drop + clic droit complet Bitvise
            Table(displayedItems, selection: $state.selectedItemIds, sortOrder: $state.sortOrder) {
                TableColumn("Nom", value: \.name) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.isDirectory ? "folder.fill" : "doc.text")
                            .foregroundColor(item.isDirectory ? .yellow : .secondary)
                        Text(item.name)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .modifier(CompatDraggableModifier(payload: "\(isRemote ? "REMOTE" : "LOCAL")::\(item.path)"))
                }
                .width(min: 140, ideal: 210)

                TableColumn("Taille", value: \.size) { item in
                    Text(item.formattedSize)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 65, ideal: 80)

                TableColumn("Modifié le", value: \.formattedDate) { item in
                    Text(item.formattedDate)
                        .font(.system(.caption, design: .monospaced))
                }
                .width(min: 105, ideal: 125)

                TableColumn("Droits", value: \.permissions) { item in
                    Text(item.permissions)
                        .font(.system(.caption, design: .monospaced))
                }
                .width(min: 80, ideal: 95)

                TableColumn("Propriétaire", value: \.owner) { item in
                    Text(item.owner)
                        .font(.system(.caption, design: .monospaced))
                }
                .width(min: 55, ideal: 75)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(state.isDropTargeted ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .modifier(CompatDropModifier(
                isRemote: isRemote,
                isDropTargeted: $state.isDropTargeted,
                onDropFinderURLs: onDropFinderURLs,
                onDropCrossPanePayload: onDropCrossPanePayload
            ))
            .modifier(CompatTableInteractionModifier(
                selectedItemIds: state.selectedItemIds,
                itemsForIds: { ids in items(for: ids) },
                menuContent: { sel in contextMenuContent(for: sel) },
                onPrimaryAction: { targets in
                    if targets.count == 1, let target = targets.first {
                        openOrTransfer(target)
                    }
                }
            ))

            Divider()

            // Pied de volet : compteur, sélection et raccourcis rapides
            HStack(spacing: 8) {
                let sel = selectedItems
                if sel.isEmpty {
                    Text("\(displayedItems.count) éléments")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("\(sel.count) sélectionné(s) / \(displayedItems.count)")
                        .font(.caption)
                        .foregroundColor(.primary)
                }

                Spacer()

                if !sel.isEmpty {
                    if sel.count == 1, sel[0].isDirectory {
                        Button("Ouvrir") {
                            onNavigate(sel[0].path)
                        }
                        .controlSize(.small)
                    }

                    if sel.count == 1, !sel[0].isDirectory, let prev = onPreviewFile {
                        Button("👁 Aperçu") {
                            prev(sel[0])
                        }
                        .controlSize(.small)
                    }

                    if isRemote, sel.count == 1, !sel[0].isDirectory, onEditRemoteFile != nil {
                        Button("Éditer") {
                            onEditRemoteFile?(sel[0])
                        }
                        .controlSize(.small)
                    }

                    Button(isRemote ? "⬇ Télécharger (\(sel.count))" : "⬆ Envoyer (\(sel.count))") {
                        onActionTransfer(sel)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .alert("Nouveau dossier", isPresented: $state.showingNewFolderAlert) {
            TextField("Nom du dossier", text: $state.newFolderName)
            Button("Créer") {
                if !state.newFolderName.isEmpty {
                    onCreateFolder(state.newFolderName)
                    state.newFolderName = ""
                }
            }
            Button("Annuler", role: .cancel) { state.newFolderName = "" }
        }
        .alert("Nouveau fichier vide", isPresented: $state.showingNewFileAlert) {
            TextField("Nom du fichier (ex: notes.txt)", text: $state.newFileName)
            Button("Créer") {
                if !state.newFileName.isEmpty {
                    onCreateFile(state.newFileName)
                    state.newFileName = ""
                }
            }
            Button("Annuler", role: .cancel) { state.newFileName = "" }
        }
        .alert("Renommer", isPresented: $state.showingRenameAlert) {
            TextField("Nouveau nom", text: $state.newRenameName)
            Button("Valider") {
                if let target = state.renameTargetItem, !state.newRenameName.isEmpty {
                    onRename(target, state.newRenameName)
                }
            }
            Button("Annuler", role: .cancel) {}
        }
        .alert("Confirmer la suppression", isPresented: $state.showingDeleteConfirm) {
            Button("Supprimer définitivement", role: .destructive) {
                onDelete(state.deleteTargetItems)
                state.deleteTargetItems.removeAll()
                state.selectedItemIds.removeAll()
            }
            Button("Annuler", role: .cancel) {
                state.deleteTargetItems.removeAll()
            }
        } message: {
            let count = state.deleteTargetItems.count
            if count == 1, let first = state.deleteTargetItems.first {
                Text("Voulez-vous vraiment supprimer « \(first.name) » (\(isRemote ? "serveur distant" : "Mac local")) ? Cette action est irréversible.")
            } else {
                Text("Voulez-vous vraiment supprimer ces \(count) éléments (\(isRemote ? "serveur distant" : "Mac local")) ? Cette action est irréversible.")
            }
        }
        .alert("Créer une archive ZIP", isPresented: $state.showingZipAlert) {
            TextField("Nom de l'archive (ex: archive.zip)", text: $state.zipArchiveName)
            Button("Compresser") {
                if !state.zipTargetItems.isEmpty {
                    onCompressItems?(state.zipTargetItems, state.zipArchiveName)
                }
                state.zipTargetItems.removeAll()
                state.zipArchiveName = ""
            }
            Button("Annuler", role: .cancel) {
                state.zipTargetItems.removeAll()
                state.zipArchiveName = ""
            }
        } message: {
            Text("Compresser \(state.zipTargetItems.count) élément(s) dans le dossier courant.")
        }
        .alert("Créer un lien symbolique (ln -s)", isPresented: $state.showingSymlinkAlert) {
            TextField("Nom du lien", text: $state.symlinkLinkName)
            Button("Créer") {
                if !state.symlinkLinkName.isEmpty && !state.symlinkTargetPath.isEmpty {
                    onCreateSymlink?(state.symlinkTargetPath, state.symlinkLinkName)
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Cible : \(state.symlinkTargetPath)")
        }
        .sheet(isPresented: $state.showingPropertiesSheet) {
            if let item = state.propertiesTargetItem {
                FilePropertiesSheet(
                    item: item,
                    isRemote: isRemote,
                    onSavePermissions: { newOctal, recursive in
                        onChangePermissions?(item, newOctal, recursive)
                    },
                    onCalculateFolderSize: onCalculateFolderSize != nil ? {
                        await onCalculateFolderSize!(item)
                    } : nil
                )
            }
        }
    }

    @ViewBuilder
    private func contextMenuContent(for sel: [FileItem]) -> some View {
        if !sel.isEmpty {
            let countLabel = sel.count > 1 ? " (\(sel.count) éléments)" : ""

            // 0. Ouvrir le dossier directement
            if sel.count == 1, let single = sel.first, single.isDirectory {
                Button {
                    onNavigate(single.path)
                } label: {
                    Label("Ouvrir le dossier", systemImage: "folder")
                }
                Divider()
            }

            // 1. Transfert Bitvise (simple ou multiple)
            Button {
                onActionTransfer(sel)
            } label: {
                Label(
                    isRemote ? "Télécharger\(countLabel)" : "Envoyer (Upload)\(countLabel)",
                    systemImage: isRemote ? "arrow.down.circle" : "arrow.up.circle"
                )
            }

            // Aperçu rapide intégré
            if sel.count == 1, let single = sel.first, !single.isDirectory, let prev = onPreviewFile {
                Button {
                    prev(single)
                } label: {
                    Label("Aperçu rapide", systemImage: "eye")
                }
            }

            // Éditeur de code intégré (coloration syntaxique + Cmd+S)
            if isRemote, sel.count == 1, let single = sel.first, !single.isDirectory, let builtInEdit = onEditInBuiltInEditor {
                Button {
                    builtInEdit(single)
                } label: {
                    Label("Éditer le code dans MacVise", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            // Édition directe (auto-upload Cmd+S) sur fichier distant unique
            if isRemote, sel.count == 1, let single = sel.first, !single.isDirectory, onEditRemoteFile != nil {
                Button {
                    onEditRemoteFile?(single)
                } label: {
                    Label("Éditer sur Mac (éditeur externe)", systemImage: "square.and.pencil")
                }
            }

            if isRemote, let openTerm = onOpenInTerminal {
                let targetDir = (sel.count == 1 && sel[0].isDirectory) ? sel[0].path : currentPath
                Button {
                    openTerm(targetDir)
                } label: {
                    Label("Ouvrir dans la Console SSH", systemImage: "terminal")
                }
            }

            // Compression / Décompression d'archives (.zip, .tar.gz, .tgz, .tar)
            if !sel.isEmpty, onCompressItems != nil {
                Button {
                    state.zipTargetItems = sel
                    state.zipArchiveName = sel.count == 1 ? "\(sel[0].name).zip" : "archive.zip"
                    state.showingZipAlert = true
                } label: {
                    Label(sel.count == 1 ? "Compresser en .zip..." : "Compresser \(sel.count) éléments en .zip...", systemImage: "archivebox")
                }
            }

            if sel.count == 1, let single = sel.first, !single.isDirectory, let extractFn = onExtractArchive {
                let lower = single.name.lowercased()
                if lower.hasSuffix(".zip") || lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar") || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tar.xz") {
                    Button {
                        extractFn(single)
                    } label: {
                        Label("Décompresser ici", systemImage: "arrow.up.bin")
                    }
                }
            }

            Divider()

            // 2. Presse-papier Bitvise (Copier / Couper / Coller / Copier chemin)
            if let first = sel.first {
                Button {
                    state.clipboardItem = first
                    state.isCutOperation = false
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(first.path, forType: .string)
                } label: {
                    Label("Copier", systemImage: "doc.on.doc")
                }

                Button {
                    state.clipboardItem = first
                    state.isCutOperation = true
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(first.path, forType: .string)
                } label: {
                    Label("Couper", systemImage: "scissors")
                }

                Button {
                    let paths = sel.map { $0.path }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(paths, forType: .string)
                } label: {
                    Label("Copier le chemin complet", systemImage: "link")
                }
            }

            if let clip = state.clipboardItem {
                Button {
                    onPaste?(clip, state.isCutOperation)
                    if state.isCutOperation { state.clipboardItem = nil }
                } label: {
                    Label("Coller '\(clip.name)' ici", systemImage: "doc.on.clipboard")
                }
            }

            Divider()

            // 3. Gestion & Organisation (avec confirmation avant suppression !)
            if sel.count == 1, let single = sel.first {
                Button {
                    state.renameTargetItem = single
                    state.newRenameName = single.name
                    state.showingRenameAlert = true
                } label: {
                    Label("Renommer...", systemImage: "pencil")
                }

                if onDuplicate != nil {
                    Button {
                        onDuplicate?(single)
                    } label: {
                        Label("Dupliquer", systemImage: "plus.square.on.square")
                    }
                }

                if isRemote && onCreateSymlink != nil {
                    Button {
                        state.symlinkTargetPath = single.path
                        state.symlinkLinkName = "\(single.name)_link"
                        state.showingSymlinkAlert = true
                    } label: {
                        Label("Créer lien symbolique (ln -s)...", systemImage: "arrow.triangle.branch")
                    }
                }

                if !isRemote {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: single.path)])
                    } label: {
                        Label("Révéler dans le Finder", systemImage: "finder")
                    }
                }
            }

            Button(role: .destructive) {
                state.deleteTargetItems = sel
                state.showingDeleteConfirm = true
            } label: {
                Label("Supprimer\(countLabel)...", systemImage: "trash")
            }

            if sel.count == 1, let single = sel.first {
                Divider()
                Button {
                    state.propertiesTargetItem = single
                    state.showingPropertiesSheet = true
                } label: {
                    Label("Propriétés & Permissions...", systemImage: "info.circle")
                }
            }
        } else {
            // Clic droit dans le vide
            Button(action: { state.showingNewFolderAlert = true }) {
                Label("Nouveau dossier", systemImage: "folder.badge.plus")
            }
            Button(action: { state.showingNewFileAlert = true }) {
                Label("Nouveau fichier vide", systemImage: "doc.badge.plus")
            }
            Button(action: onRefresh) {
                Label("Actualiser", systemImage: "arrow.clockwise")
            }
            if isRemote, let openTerm = onOpenInTerminal {
                Button {
                    openTerm(currentPath)
                } label: {
                    Label("Ouvrir ce dossier dans la Console SSH", systemImage: "terminal")
                }
            }
            if let clip = state.clipboardItem {
                Divider()
                Button {
                    onPaste?(clip, state.isCutOperation)
                    if state.isCutOperation { state.clipboardItem = nil }
                } label: {
                    Label("Coller '\(clip.name)' ici", systemImage: "doc.on.clipboard")
                }
            }
        }
    }
}

/// Gestion native du double-clic (NSTableView.doubleAction via primaryAction) et du clic droit sur macOS 13+ (Intel & Apple Silicon)
private struct CompatTableInteractionModifier<MenuContent: View>: ViewModifier {
    let selectedItemIds: Set<FileItem.ID>
    let itemsForIds: (Set<FileItem.ID>) -> [FileItem]
    let menuContent: ([FileItem]) -> MenuContent
    let onPrimaryAction: ([FileItem]) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.contextMenu(forSelectionType: FileItem.ID.self) { ids in
                let sel = itemsForIds(ids)
                menuContent(sel)
            } primaryAction: { ids in
                let targets = itemsForIds(ids)
                onPrimaryAction(targets)
            }
        } else {
            content
                .contextMenu {
                    menuContent(itemsForIds(selectedItemIds))
                }
                .onDoubleClick {
                    onPrimaryAction(itemsForIds(selectedItemIds))
                }
        }
    }
}

// Extension pour gérer le double-clic sur Table dans macOS
extension View {
    public func onDoubleClick(perform action: @escaping () -> Void) -> some View {
        self.modifier(DoubleClickHandler(action: action))
    }
}

private struct DoubleClickHandler: ViewModifier {
    let action: () -> Void
    func body(content: Content) -> some View {
        content.simultaneousGesture(
            TapGesture(count: 2).onEnded {
                action()
            }
        )
    }
}

private struct CompatDraggableModifier: ViewModifier {
    let payload: String

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.draggable(payload)
        } else {
            content
        }
    }
}

private struct CompatDropModifier: ViewModifier {
    let isRemote: Bool
    @Binding var isDropTargeted: Bool
    let onDropFinderURLs: (([URL]) -> Void)?
    let onDropCrossPanePayload: ((String) -> Void)?

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
                .dropDestination(for: URL.self) { urls, _ in
                    if isRemote, let handler = onDropFinderURLs, !urls.isEmpty {
                        handler(urls)
                        return true
                    }
                    return false
                } isTargeted: { targeted in
                    if isRemote { isDropTargeted = targeted }
                }
                .dropDestination(for: String.self) { payloads, _ in
                    guard let first = payloads.first else { return false }
                    let expectedPrefix = isRemote ? "LOCAL::" : "REMOTE::"
                    if first.hasPrefix(expectedPrefix) {
                        let srcPath = String(first.dropFirst(expectedPrefix.count))
                        onDropCrossPanePayload?(srcPath)
                        return true
                    }
                    return false
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
        } else {
            content
        }
    }
}
