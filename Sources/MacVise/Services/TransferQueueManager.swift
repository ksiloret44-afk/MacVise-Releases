import AppKit
import Foundation

@MainActor
public class TransferQueueManager: ObservableObject {
    @Published public var tasks: [TransferTask] = []
    @Published public var conflictPolicy: ConflictPolicy = .overwrite
    /// Nombre maximal de transferts simultanés (1 à 4 — défaut 3 façon Bitvise)
    @Published public var maxConcurrentTransfers: Int = 3

    public var remoteFS: RealRemoteFileSystem?
    public var localFS: LocalFileSystem?

    private var directoryFlags: [UUID: Bool] = [:]
    private var activeTaskIds: Set<UUID> = []
    private var activeProcesses: [UUID: Process] = [:]
    private var cancelledIds: Set<UUID> = []

    public var activeTransferCount: Int { activeTaskIds.count }

    public init() {}

    public func queueTransfer(
        source: FileItem,
        destinationDir: String,
        direction: TransferDirection
    ) {
        let destPath: String
        if destinationDir == "/" {
            destPath = "/\(source.name)"
        } else if destinationDir.hasSuffix("/") {
            destPath = "\(destinationDir)\(source.name)"
        } else {
            destPath = "\(destinationDir)/\(source.name)"
        }

        let task = TransferTask(
            sourcePath: source.path,
            destinationPath: destPath,
            direction: direction,
            totalBytes: max(source.size, 1),
            transferredBytes: 0,
            status: .pending,
            speed: "En attente",
            eta: ""
        )
        directoryFlags[task.id] = source.isDirectory
        tasks.append(task)
        pumpQueue()
    }

    public func cancelTask(id: UUID) {
        cancelledIds.insert(id)
        if let proc = activeProcesses[id], proc.isRunning {
            proc.terminate()
        }
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            if tasks[idx].status == .pending || tasks[idx].status == .inProgress {
                tasks[idx].status = .cancelled
                tasks[idx].speed = "Annulé"
                tasks[idx].eta = ""
            }
        }
    }

    public func retryTask(id: UUID) {
        cancelledIds.remove(id)
        if let idx = tasks.firstIndex(where: { $0.id == id }) {
            tasks[idx].status = .pending
            tasks[idx].transferredBytes = 0
            tasks[idx].errorMessage = nil
            tasks[idx].speed = "En attente"
            tasks[idx].eta = ""
            pumpQueue()
        }
    }

    public func removeTask(id: UUID) {
        if activeTaskIds.contains(id) {
            cancelTask(id: id)
        }
        tasks.removeAll { $0.id == id }
        directoryFlags.removeValue(forKey: id)
        cancelledIds.remove(id)
    }

    public func clearCompleted() {
        tasks.removeAll {
            $0.status == .completed || $0.status == .failed || $0.status == .cancelled || $0.status == .skipped
        }
    }

    /// Résout un nom unique en cas de conflit (ex: fichier.txt -> fichier (1).txt)
    public nonisolated static func resolveUniquePath(_ originalPath: String, exists: (String) -> Bool) -> String {
        guard exists(originalPath) else { return originalPath }
        let dir = (originalPath as NSString).deletingLastPathComponent
        let file = (originalPath as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        let stem = (file as NSString).deletingPathExtension

        for n in 1...999 {
            let candidateName = ext.isEmpty ? "\(file) (\(n))" : "\(stem) (\(n)).\(ext)"
            let candidate = dir == "/" ? "/\(candidateName)" : "\(dir)/\(candidateName)"
            if !exists(candidate) {
                return candidate
            }
        }
        return originalPath
    }

    /// Démarre jusqu'à `maxConcurrentTransfers` tâches en parallèle
    private func pumpQueue() {
        let limit = max(1, min(4, maxConcurrentTransfers))
        while activeTaskIds.count < limit {
            guard let index = tasks.firstIndex(where: { $0.status == .pending }) else { return }
            startTask(at: index)
        }
    }

    private func startTask(at index: Int) {
        let taskId = tasks[index].id
        activeTaskIds.insert(taskId)
        tasks[index].status = .inProgress
        tasks[index].speed = "Démarrage..."
        var task = tasks[index]
        let isDir = directoryFlags[task.id] ?? false
        let policy = self.conflictPolicy

        Task { [weak self] in
            guard let self = self else { return }
            if let remote = self.remoteFS, remote.isConnected {
                // 1. Gestion des conflits (Skip / Rename / Resume / Overwrite)
                if policy == .skip || policy == .rename {
                    let targetExists: Bool
                    if task.direction == .download {
                        targetExists = FileManager.default.fileExists(atPath: task.destinationPath)
                    } else {
                        targetExists = await remote.remoteFileExists(path: task.destinationPath)
                    }

                    if targetExists {
                        if policy == .skip {
                            if let idx = self.tasks.firstIndex(where: { $0.id == taskId }) {
                                self.tasks[idx].status = .skipped
                                self.tasks[idx].speed = "Déjà présent"
                            }
                            remote.onLog?("[Transfert] Ignoré (existe déjà) : \(task.destinationPath)")
                            self.finishTask(id: taskId)
                            return
                        } else if policy == .rename {
                            var newDest = task.destinationPath
                            if task.direction == .download {
                                newDest = Self.resolveUniquePath(task.destinationPath) {
                                    FileManager.default.fileExists(atPath: $0)
                                }
                            } else {
                                let dir = (task.destinationPath as NSString).deletingLastPathComponent
                                let file = (task.destinationPath as NSString).lastPathComponent
                                let ext = (file as NSString).pathExtension
                                let stem = (file as NSString).deletingPathExtension
                                for n in 1...99 {
                                    let candName = ext.isEmpty ? "\(file) (\(n))" : "\(stem) (\(n)).\(ext)"
                                    let candPath = dir == "/" ? "/\(candName)" : "\(dir)/\(candName)"
                                    if !(await remote.remoteFileExists(path: candPath)) {
                                        newDest = candPath
                                        break
                                    }
                                }
                            }
                            task.destinationPath = newDest
                            if let idx = self.tasks.firstIndex(where: { $0.id == taskId }) {
                                self.tasks[idx].destinationPath = newDest
                            }
                        }
                    }
                }

                let startTime = Date()
                let totalBytes = task.totalBytes

                let onProc: @Sendable (Process) -> Void = { [weak self] proc in
                    Task { @MainActor [weak self] in
                        self?.activeProcesses[taskId] = proc
                    }
                }
                let onProg: @Sendable (Int64) -> Void = { [weak self] currentBytes in
                    Task { @MainActor [weak self] in
                        guard let self = self,
                              let idx = self.tasks.firstIndex(where: { $0.id == taskId }),
                              self.tasks[idx].status == .inProgress else { return }
                        let elapsed = max(Date().timeIntervalSince(startTime), 0.1)
                        let rate = Double(currentBytes) / elapsed
                        self.tasks[idx].transferredBytes = min(totalBytes, currentBytes)
                        if rate > 0 {
                            let speedStr = ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file)
                            self.tasks[idx].speed = "\(speedStr)/s"
                            let remaining = max(0, Double(totalBytes - currentBytes) / rate)
                            self.tasks[idx].eta = remaining > 1 ? "~\(Int(remaining))s" : ""
                        }
                    }
                }

                let (success, error): (Bool, String?)
                if policy == .resume {
                    (success, error) = await remote.transferFileWithResume(
                        sourcePath: task.sourcePath,
                        destinationPath: task.destinationPath,
                        direction: task.direction,
                        isDirectory: isDir,
                        onProcessCreated: onProc,
                        onProgressBytes: onProg
                    )
                } else {
                    (success, error) = await remote.transferFile(
                        sourcePath: task.sourcePath,
                        destinationPath: task.destinationPath,
                        direction: task.direction,
                        isDirectory: isDir,
                        onProcessCreated: onProc,
                        onProgressBytes: onProg
                    )
                }

                let elapsed = max(Date().timeIntervalSince(startTime), 0.1)
                let wasCancelled = self.cancelledIds.contains(taskId)

                if let idx = self.tasks.firstIndex(where: { $0.id == taskId }) {
                    if wasCancelled {
                        self.tasks[idx].status = .cancelled
                        self.tasks[idx].speed = "Annulé"
                        self.tasks[idx].eta = ""
                    } else if success {
                        self.tasks[idx].transferredBytes = totalBytes
                        self.tasks[idx].status = .completed
                        let bytesPerSec = Int64(Double(totalBytes) / elapsed)
                        let speedStr = ByteCountFormatter.string(fromByteCount: bytesPerSec, countStyle: .file)
                        self.tasks[idx].speed = "\(speedStr)/s"
                        self.tasks[idx].eta = ""
                        remote.onLog?("[Transfert] ✅ Terminé : \((task.sourcePath as NSString).lastPathComponent)")
                        if totalBytes > 5_000_000 {
                            NSSound(named: "Glass")?.play()
                        }
                    } else {
                        self.tasks[idx].status = .failed
                        self.tasks[idx].errorMessage = error
                        self.tasks[idx].speed = "Échec"
                        self.tasks[idx].eta = ""
                        remote.onLog?("[Transfert Erreur] \(error ?? "Erreur inconnue")")
                    }
                }

                if success && !wasCancelled && self.activeTaskIds.count <= 1 {
                    if task.direction == .upload {
                        await remote.refresh()
                    } else {
                        self.localFS?.refresh()
                    }
                }
            } else {
                if let idx = self.tasks.firstIndex(where: { $0.id == taskId }) {
                    self.tasks[idx].status = .failed
                    self.tasks[idx].errorMessage = "Non connecté au serveur"
                    self.tasks[idx].speed = "Échec"
                }
            }

            self.finishTask(id: taskId)
        }
    }

    private func finishTask(id: UUID) {
        activeProcesses.removeValue(forKey: id)
        activeTaskIds.remove(id)
        pumpQueue()
    }
}
