import Foundation

public struct FileItem: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var path: String
    public var isDirectory: Bool
    public var size: Int64
    public var modificationDate: Date?
    public var displayDate: String?
    public var permissions: String
    public var owner: String
    public var isHidden: Bool {
        name.hasPrefix(".")
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64 = 0,
        modificationDate: Date? = nil,
        displayDate: String? = nil,
        permissions: String = "rw-r--r--",
        owner: String = ""
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
        self.displayDate = displayDate
        self.permissions = permissions
        self.owner = owner
    }

    public var formattedSize: String {
        if isDirectory { return "--" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    public var formattedDate: String {
        if let displayDate = displayDate, !displayDate.isEmpty {
            return displayDate
        }
        guard let date = modificationDate else { return "--" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

public enum TransferDirection: String, Codable, Sendable {
    case upload
    case download
}

public enum TransferStatus: String, Codable, Sendable {
    case pending = "En attente"
    case inProgress = "En cours"
    case completed = "Terminé"
    case failed = "Échoué"
    case cancelled = "Annulé"
    case skipped = "Ignoré"
    case paused = "En pause"
}

public enum ConflictPolicy: String, Codable, CaseIterable, Sendable {
    case overwrite = "Écraser"
    case resume = "Reprendre (Resume)"
    case skip = "Ignorer si existe"
    case rename = "Renommer auto"
}

public struct TransferTask: Identifiable, Sendable {
    public let id: UUID
    public let sourcePath: String
    public var destinationPath: String
    public let direction: TransferDirection
    public let totalBytes: Int64
    public var transferredBytes: Int64
    public var status: TransferStatus
    public var errorMessage: String?
    public var speed: String
    public var eta: String

    public init(
        id: UUID = UUID(),
        sourcePath: String,
        destinationPath: String,
        direction: TransferDirection,
        totalBytes: Int64 = 0,
        transferredBytes: Int64 = 0,
        status: TransferStatus = .pending,
        errorMessage: String? = nil,
        speed: String = "0 Ko/s",
        eta: String = ""
    ) {
        self.id = id
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.direction = direction
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.status = status
        self.errorMessage = errorMessage
        self.speed = speed
        self.eta = eta
    }

    public var progressFraction: Double {
        guard totalBytes > 0 else { return 0.0 }
        return min(1.0, Double(transferredBytes) / Double(totalBytes))
    }

    public var percentageText: String {
        "\(Int(round(progressFraction * 100)))%"
    }
}
