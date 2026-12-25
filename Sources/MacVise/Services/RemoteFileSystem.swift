import Foundation

@MainActor
public protocol RemoteFileSystemProtocol: ObservableObject {
    var isConnected: Bool { get }
    var currentPath: String { get set }
    var items: [FileItem] { get set }
    var showHiddenFiles: Bool { get set }
    var errorMessage: String? { get set }

    func connect(profile: SSHProfile, password: String?) async throws
    func disconnect() async
    func navigateTo(path: String) async
    func navigateUp() async
    func refresh() async
    func createDirectory(named name: String) async -> Bool
    func delete(item: FileItem) async -> Bool
    func rename(item: FileItem, to newName: String) async -> Bool
    func changePermissions(item: FileItem, permissions: String) async -> Bool
}

@MainActor
public class MockRemoteFileSystem: ObservableObject, RemoteFileSystemProtocol {
    @Published public var isConnected: Bool = false
    @Published public var currentPath: String = "/home/admin"
    @Published public var items: [FileItem] = []
    @Published public var showHiddenFiles: Bool = false
    @Published public var errorMessage: String? = nil

    private var virtualFS: [String: [FileItem]] = [:]

    public init() {
        setupDemoData()
    }

    private func setupDemoData() {
        virtualFS["/"] = [
            FileItem(name: "bin", path: "/bin", isDirectory: true, permissions: "drwxr-xr-x", owner: "root"),
            FileItem(name: "etc", path: "/etc", isDirectory: true, permissions: "drwxr-xr-x", owner: "root"),
            FileItem(name: "home", path: "/home", isDirectory: true, permissions: "drwxr-xr-x", owner: "root"),
            FileItem(name: "var", path: "/var", isDirectory: true, permissions: "drwxr-xr-x", owner: "root"),
            FileItem(name: "usr", path: "/usr", isDirectory: true, permissions: "drwxr-xr-x", owner: "root")
        ]
        virtualFS["/home"] = [
            FileItem(name: "admin", path: "/home/admin", isDirectory: true, permissions: "drwxr-xr-x", owner: "admin")
        ]
        virtualFS["/home/admin"] = [
            FileItem(name: ".bashrc", path: "/home/admin/.bashrc", isDirectory: false, size: 3771, modificationDate: Date(), permissions: "-rw-r--r--", owner: "admin"),
            FileItem(name: ".profile", path: "/home/admin/.profile", isDirectory: false, size: 807, modificationDate: Date(), permissions: "-rw-r--r--", owner: "admin"),
            FileItem(name: "nginx.conf", path: "/home/admin/nginx.conf", isDirectory: false, size: 2450, modificationDate: Date().addingTimeInterval(-3600 * 24), permissions: "-rw-r--r--", owner: "admin"),
            FileItem(name: "docker-compose.yml", path: "/home/admin/docker-compose.yml", isDirectory: false, size: 1024, modificationDate: Date().addingTimeInterval(-3600 * 5), permissions: "-rw-r--r--", owner: "admin"),
            FileItem(name: "web_app", path: "/home/admin/web_app", isDirectory: true, permissions: "drwxr-xr-x", owner: "admin"),
            FileItem(name: "backup.tar.gz", path: "/home/admin/backup.tar.gz", isDirectory: false, size: 154820120, modificationDate: Date().addingTimeInterval(-3600 * 48), permissions: "-rw-------", owner: "admin")
        ]
    }

    public func connect(profile: SSHProfile, password: String?) async throws {
        // Simulation de connexion réseau
        try await Task.sleep(nanoseconds: 500_000_000)
        self.isConnected = true
        self.currentPath = profile.initialRemoteDir.isEmpty ? "/home/admin" : profile.initialRemoteDir
        await refresh()
    }

    public func disconnect() async {
        self.isConnected = false
        self.items = []
    }

    public func navigateTo(path: String) async {
        guard isConnected else { return }
        self.currentPath = path
        await refresh()
    }

    public func navigateUp() async {
        guard isConnected else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        let target = parent.isEmpty ? "/" : parent
        await navigateTo(path: target)
    }

    public func refresh() async {
        guard isConnected else { return }
        let list = virtualFS[currentPath] ?? []
        self.items = list.filter { showHiddenFiles ? true : !$0.isHidden }.sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory && !$1.isDirectory
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    public func createDirectory(named name: String) async -> Bool {
        guard isConnected else { return false }
        let newPath = (currentPath as NSString).appendingPathComponent(name)
        let newItem = FileItem(name: name, path: newPath, isDirectory: true, permissions: "drwxr-xr-x", owner: "admin")
        var currentItems = virtualFS[currentPath] ?? []
        currentItems.append(newItem)
        virtualFS[currentPath] = currentItems
        virtualFS[newPath] = []
        await refresh()
        return true
    }

    public func delete(item: FileItem) async -> Bool {
        guard isConnected else { return false }
        var currentItems = virtualFS[currentPath] ?? []
        currentItems.removeAll { $0.id == item.id }
        virtualFS[currentPath] = currentItems
        if item.isDirectory {
            virtualFS.removeValue(forKey: item.path)
        }
        await refresh()
        return true
    }

    public func rename(item: FileItem, to newName: String) async -> Bool {
        guard isConnected else { return false }
        let newPath = ((item.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(newName)
        var currentItems = virtualFS[currentPath] ?? []
        if let idx = currentItems.firstIndex(where: { $0.id == item.id }) {
            currentItems[idx].name = newName
            currentItems[idx].path = newPath
            virtualFS[currentPath] = currentItems
            await refresh()
            return true
        }
        return false
    }

    public func changePermissions(item: FileItem, permissions: String) async -> Bool {
        guard isConnected else { return false }
        var currentItems = virtualFS[currentPath] ?? []
        if let idx = currentItems.firstIndex(where: { $0.id == item.id }) {
            currentItems[idx].permissions = permissions
            virtualFS[currentPath] = currentItems
            await refresh()
            return true
        }
        return false
    }

    public func paste(item: FileItem, isCut: Bool) async -> Bool {
        guard isConnected else { return false }
        let destPath = (currentPath as NSString).appendingPathComponent(item.name)
        let newItem = FileItem(
            name: item.name,
            path: destPath,
            isDirectory: item.isDirectory,
            size: item.size,
            modificationDate: Date(),
            permissions: item.permissions,
            owner: "admin"
        )
        var currentItems = virtualFS[currentPath] ?? []
        currentItems.append(newItem)
        virtualFS[currentPath] = currentItems
        await refresh()
        return true
    }
}
