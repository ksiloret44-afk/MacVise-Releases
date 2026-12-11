import SwiftUI

public class FilePropertiesState: ObservableObject {
    @Published public var ownerRead: Bool = true
    @Published public var ownerWrite: Bool = true
    @Published public var ownerExec: Bool = false

    @Published public var groupRead: Bool = true
    @Published public var groupWrite: Bool = false
    @Published public var groupExec: Bool = false

    @Published public var otherRead: Bool = true
    @Published public var otherWrite: Bool = false
    @Published public var otherExec: Bool = false

    @Published public var applyRecursive: Bool = false
    @Published public var calculatedSize: String? = nil
    @Published public var isCalculatingSize: Bool = false

    public init(item: FileItem) {
        parsePermissions(item.permissions)
    }

    public var octalString: String {
        let u = (ownerRead ? 4 : 0) + (ownerWrite ? 2 : 0) + (ownerExec ? 1 : 0)
        let g = (groupRead ? 4 : 0) + (groupWrite ? 2 : 0) + (groupExec ? 1 : 0)
        let o = (otherRead ? 4 : 0) + (otherWrite ? 2 : 0) + (otherExec ? 1 : 0)
        return "0\(u)\(g)\(o)"
    }

    public func computedPOSIXString(isDirectory: Bool) -> String {
        let prefix = isDirectory ? "d" : "-"
        let u = "\(ownerRead ? "r" : "-")\(ownerWrite ? "w" : "-")\(ownerExec ? "x" : "-")"
        let g = "\(groupRead ? "r" : "-")\(groupWrite ? "w" : "-")\(groupExec ? "x" : "-")"
        let o = "\(otherRead ? "r" : "-")\(otherWrite ? "w" : "-")\(otherExec ? "x" : "-")"
        return "\(prefix)\(u)\(g)\(o)"
    }

    private func parsePermissions(_ p: String) {
        if p.count >= 10 {
            let chars = Array(p)
            ownerRead = chars[1] == "r"
            ownerWrite = chars[2] == "w"
            ownerExec = chars[3] == "x" || chars[3] == "s"

            groupRead = chars[4] == "r"
            groupWrite = chars[5] == "w"
            groupExec = chars[6] == "x" || chars[6] == "s"

            otherRead = chars[7] == "r"
            otherWrite = chars[8] == "w"
            otherExec = chars[9] == "x" || chars[9] == "t"
        }
    }
}

public struct FilePropertiesSheet: View {
    let item: FileItem
    let isRemote: Bool
    let onSavePermissions: ((String, Bool) -> Void)?
    let onCalculateFolderSize: (() async -> String)?
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state: FilePropertiesState

    public init(
        item: FileItem,
        isRemote: Bool,
        onSavePermissions: ((String, Bool) -> Void)? = nil,
        onCalculateFolderSize: (() async -> String)? = nil
    ) {
        self.item = item
        self.isRemote = isRemote
        self.onSavePermissions = onSavePermissions
        self.onCalculateFolderSize = onCalculateFolderSize
        self._state = StateObject(wrappedValue: FilePropertiesState(item: item))
    }

    public var body: some View {
        VStack(spacing: 14) {
            // En-tête Bitvise Properties
            HStack(spacing: 12) {
                Image(systemName: item.isDirectory ? "folder.fill" : "doc.text.fill")
                    .font(.system(size: 32))
                    .foregroundColor(item.isDirectory ? .yellow : .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.headline)
                    Text(item.path)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.top, 8)

            Divider()

            // Infos générales (compatible dès macOS 12 Monterey)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Text("Type :").fontWeight(.medium).frame(width: 92, alignment: .leading)
                    Text(item.isDirectory ? "Dossier de fichiers" : "Fichier")
                }
                HStack(alignment: .top, spacing: 12) {
                    Text("Emplacement :").fontWeight(.medium).frame(width: 92, alignment: .leading)
                    Text((item.path as NSString).deletingLastPathComponent)
                }
                HStack(alignment: .center, spacing: 12) {
                    Text("Taille :").fontWeight(.medium).frame(width: 92, alignment: .leading)
                    HStack(spacing: 8) {
                        if item.isDirectory && isRemote {
                            if state.isCalculatingSize {
                                ProgressView().controlSize(.mini)
                                Text("Calcul en cours...")
                            } else if let calc = state.calculatedSize {
                                Text(calc).fontWeight(.semibold)
                            } else {
                                Button("Calculer (du -sh)") {
                                    guard let calcFn = onCalculateFolderSize else { return }
                                    state.isCalculatingSize = true
                                    Task {
                                        let result = await calcFn()
                                        await MainActor.run {
                                            state.calculatedSize = result
                                            state.isCalculatingSize = false
                                        }
                                    }
                                }
                                .controlSize(.mini)
                            }
                        } else {
                            Text("\(item.formattedSize) (\(item.size) octets)")
                        }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    Text("Modifié le :").fontWeight(.medium).frame(width: 92, alignment: .leading)
                    Text(item.formattedDate)
                }
                HStack(alignment: .top, spacing: 12) {
                    Text("Propriétaire :").fontWeight(.medium).frame(width: 92, alignment: .leading)
                    Text(item.owner.isEmpty ? "Inconnu" : item.owner)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)

            Divider()

            // Permissions POSIX (exactement comme le dialogue Properties de Bitvise)
            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions POSIX (Chmod)")
                    .font(.subheadline)
                    .fontWeight(.semibold)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text("").frame(width: 90, alignment: .leading)
                        Text("Lecture (r)").font(.caption).foregroundColor(.secondary).frame(width: 78, alignment: .center)
                        Text("Écriture (w)").font(.caption).foregroundColor(.secondary).frame(width: 78, alignment: .center)
                        Text("Exécution (x)").font(.caption).foregroundColor(.secondary).frame(width: 84, alignment: .center)
                    }
                    HStack(spacing: 12) {
                        Text("Propriétaire").font(.caption).fontWeight(.medium).frame(width: 90, alignment: .leading)
                        Toggle("", isOn: $state.ownerRead).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.ownerWrite).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.ownerExec).frame(width: 84, alignment: .center)
                    }
                    HStack(spacing: 12) {
                        Text("Groupe").font(.caption).fontWeight(.medium).frame(width: 90, alignment: .leading)
                        Toggle("", isOn: $state.groupRead).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.groupWrite).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.groupExec).frame(width: 84, alignment: .center)
                    }
                    HStack(spacing: 12) {
                        Text("Autres").font(.caption).fontWeight(.medium).frame(width: 90, alignment: .leading)
                        Toggle("", isOn: $state.otherRead).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.otherWrite).frame(width: 78, alignment: .center)
                        Toggle("", isOn: $state.otherExec).frame(width: 84, alignment: .center)
                    }
                }
                .toggleStyle(.checkbox)

                if item.isDirectory && isRemote {
                    Toggle("Appliquer récursivement aux sous-dossiers et fichiers (chmod -R)", isOn: $state.applyRecursive)
                        .font(.caption)
                        .padding(.top, 4)
                }

                HStack {
                    Text("Valeur octale :")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(state.octalString)
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.bold)
                    Spacer()
                    Text("Attributs :")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(state.computedPOSIXString(isDirectory: item.isDirectory))
                        .font(.system(.caption, design: .monospaced))
                }
                .padding(.top, 4)
            }
            .padding(10)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(6)

            Spacer()

            // Boutons d'action
            HStack {
                Button("Fermer") {
                    dismiss()
                }
                Spacer()
                if isRemote && onSavePermissions != nil {
                    Button("Appliquer Chmod") {
                        onSavePermissions?(state.octalString, state.applyRecursive)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
        .frame(width: 460, height: 460)
    }
}
