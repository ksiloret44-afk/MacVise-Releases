import Foundation

@MainActor
public class LocalFileSystem: ObservableObject {
    @Published public var currentPath: String = ""
    @Published public var items: [FileItem] = []
    @Published public var showHiddenFiles: Bool = false
    @Published public var errorMessage: String? = nil

    @Published public private(set) var backHistory: [String] = []
    @Published public private(set) var forwardHistory: [String] = []

    public var canGoBack: Bool { !backHistory.isEmpty }
    public var canGoForward: Bool { !forwardHistory.isEmpty }

    private let fileManager = FileManager.default

    public init(initialPath: String? = nil) {
        let path = initialPath ?? fileManager.homeDirectoryForCurrentUser.path
        self.currentPath = path
        loadItems(at: path)
    }

    public func navigateTo(path: String, recordHistory: Bool = true) {
        let expanded = NSString(string: path).expandingTildeInPath
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
            if recordHistory && !currentPath.isEmpty && currentPath != expanded {
                backHistory.append(currentPath)
                forwardHistory.removeAll()
            }
            self.currentPath = expanded
            loadItems(at: expanded)
        } else {
            self.errorMessage = "Le dossier n'existe pas: \(path)"
        }
    }

    public func goBack() {
        guard let prev = backHistory.popLast() else { return }
        forwardHistory.append(currentPath)
        navigateTo(path: prev, recordHistory: false)
    }

    public func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        backHistory.append(currentPath)
        navigateTo(path: next, recordHistory: false)
    }

    public func navigateUp() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        if !parent.isEmpty && parent != currentPath {
            navigateTo(path: parent)
        }
    }

    public func navigateHome() {
        navigateTo(path: fileManager.homeDirectoryForCurrentUser.path)
    }

    public func refresh() {
        loadItems(at: currentPath)
    }

    public func loadItems(at path: String) {
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: URL(fileURLWithPath: path),
                includingPropertiesForKeys: [.isDirectoryKey],
                options: showHiddenFiles ? [] : [.skipsHiddenFiles]
            )

            var result: [FileItem] = []
            for url in urls {
                let attrs = (try? fileManager.attributesOfItem(atPath: url.path)) ?? [:]
                let isDirectory = (attrs[.type] as? FileAttributeType) == .typeDirectory
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let date = attrs[.modificationDate] as? Date
                let permsInt = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
                let ownerName = (attrs[.ownerAccountName] as? String) ?? NSUserName()
                let permsString = formatPOSIX(mode: permsInt, isDirectory: isDirectory)

                let item = FileItem(
                    name: url.lastPathComponent,
                    path: url.path,
                    isDirectory: isDirectory,
                    size: size,
                    modificationDate: date,
                    permissions: permsString,
                    owner: ownerName
                )
                result.append(item)
            }

            self.items = result.sorted {
                if $0.isDirectory != $1.isDirectory {
                    return $0.isDirectory && !$1.isDirectory
                }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            self.errorMessage = nil
        } catch {
            self.errorMessage = error.localizedDescription
            self.items = []
        }
    }

    public func createDirectory(named name: String) -> Bool {
        let newPath = (currentPath as NSString).appendingPathComponent(name)
        do {
            try fileManager.createDirectory(atPath: newPath, withIntermediateDirectories: false)
            refresh()
            return true
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    public func createEmptyFile(named name: String) -> Bool {
        let newPath = (currentPath as NSString).appendingPathComponent(name)
        let ok = fileManager.createFile(atPath: newPath, contents: Data())
        if ok { refresh() }
        return ok
    }

    public func delete(item: FileItem) -> Bool {
        do {
            try fileManager.removeItem(atPath: item.path)
            refresh()
            return true
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    public func deleteMultiple(items: [FileItem]) -> Bool {
        var allOk = true
        for item in items {
            do {
                try fileManager.removeItem(atPath: item.path)
            } catch {
                self.errorMessage = error.localizedDescription
                allOk = false
            }
        }
        refresh()
        return allOk
    }

    public func rename(item: FileItem, to newName: String) -> Bool {
        let newPath = ((item.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        do {
            try fileManager.moveItem(atPath: item.path, toPath: newPath)
            refresh()
            return true
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    public func paste(item: FileItem, isCut: Bool) -> Bool {
        let destPath = (currentPath as NSString).appendingPathComponent(item.name)
        do {
            if isCut {
                try fileManager.moveItem(atPath: item.path, toPath: destPath)
            } else {
                try fileManager.copyItem(atPath: item.path, toPath: destPath)
            }
            refresh()
            return true
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    /// Compresse un ou plusieurs fichiers/dossiers locaux en archive .zip dans le dossier courant
    public func compressItems(_ targetItems: [FileItem], archiveName: String) -> Bool {
        guard !targetItems.isEmpty else { return false }
        var cleanName = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.isEmpty { cleanName = "archive.zip" }
        if !cleanName.lowercased().hasSuffix(".zip") { cleanName += ".zip" }
        guard SSHSecurityValidator.isSafeFileName(cleanName) else {
            self.errorMessage = "Nom d'archive invalide."
            return false
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = URL(fileURLWithPath: currentPath)
        proc.arguments = ["-r", cleanName] + targetItems.map { $0.name }
        proc.standardOutput = Pipe()
        let errPipe = Pipe()
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                refresh()
                return true
            }
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            self.errorMessage = err.isEmpty ? "Échec de la compression ZIP." : err
            return false
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    /// Décompresse une archive locale (.zip, .tar.gz, .tgz, .tar, .tar.bz2, .tar.xz) dans le dossier courant
    public func extractArchive(_ item: FileItem) -> Bool {
        let lower = item.name.lowercased()
        let proc = Process()
        proc.currentDirectoryURL = URL(fileURLWithPath: currentPath)
        if lower.hasSuffix(".zip") {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            proc.arguments = ["-o", item.name]
        } else if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar") || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tar.xz") {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["-xf", item.name]
        } else {
            self.errorMessage = "Format d'archive non supporté."
            return false
        }
        proc.standardOutput = Pipe()
        let errPipe = Pipe()
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                refresh()
                return true
            }
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            self.errorMessage = err.isEmpty ? "Échec de la décompression." : err
            return false
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    private func formatPOSIX(mode: Int, isDirectory: Bool) -> String {
        let typeChar = isDirectory ? "d" : "-"
        let userR = (mode & 0o400) != 0 ? "r" : "-"
        let userW = (mode & 0o200) != 0 ? "w" : "-"
        let userX = (mode & 0o100) != 0 ? "x" : "-"
        let groupR = (mode & 0o040) != 0 ? "r" : "-"
        let groupW = (mode & 0o020) != 0 ? "w" : "-"
        let groupX = (mode & 0o010) != 0 ? "x" : "-"
        let otherR = (mode & 0o004) != 0 ? "r" : "-"
        let otherW = (mode & 0o002) != 0 ? "w" : "-"
        let otherX = (mode & 0o001) != 0 ? "x" : "-"
        return "\(typeChar)\(userR)\(userW)\(userX)\(groupR)\(groupW)\(groupX)\(otherR)\(otherW)\(otherX)"
    }
}
