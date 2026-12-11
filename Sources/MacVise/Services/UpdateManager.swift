import AppKit
import CryptoKit
import Foundation
import SwiftUI

public struct GitHubReleaseAsset: Codable, Sendable {
    public let name: String
    public let browser_download_url: String
    public let size: Int64?
}

public struct GitHubReleaseInfo: Codable, Sendable {
    public let tag_name: String
    public let name: String?
    public let body: String?
    public let html_url: String?
    public let assets: [GitHubReleaseAsset]

    public var cleanVersion: String {
        UpdateManager.normalizeVersion(tag_name)
    }

    public var zipAsset: GitHubReleaseAsset? {
        assets.first(where: { $0.name.lowercased().hasSuffix(".zip") && $0.name.lowercased().contains("macvise") })
            ?? assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
    }

    public var dmgAsset: GitHubReleaseAsset? {
        assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
    }

    /// Extrait un éventuel SHA-256 indiqué dans les notes de version (format: "SHA256: <64 hex>")
    public var expectedZipSHA256: String? {
        guard let text = body else { return nil }
        return UpdateManager.extractSHA256(from: text)
    }
}

public enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(String)
    case available(version: String, notes: String)
    case downloading(version: String, progress: Double, downloadedMB: Double, totalMB: Double)
    case installing(version: String)
    case error(String)
}

/// Gestionnaire de mises à jour automatiques via GitHub Releases (ksiloret44-afk/MacVise-Releases)
@MainActor
public final class UpdateManager: ObservableObject {
    public static let shared = UpdateManager()

    public static let githubRepo = "ksiloret44-afk/MacVise-Releases"
    public static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest")!
    }

    @Published public var state: UpdateState = .idle
    @Published public var showingUpdateSheet: Bool = false
    @Published public var latestRelease: GitHubReleaseInfo? = nil

    private var hasCheckedOnLaunch = false
    private var downloadTask: Task<Void, Never>? = nil

    public init() {}

    public var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.2.9"
    }

    /// Vérifie automatiquement une seule fois au lancement de l'application
    public func checkOnLaunchIfNeeded() {
        guard !hasCheckedOnLaunch else { return }
        hasCheckedOnLaunch = true

        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await checkForUpdates(automatic: true)
        }
    }

    /// Vérifie s'il existe une nouvelle release sur GitHub.
    /// Si `automatic == true` et `AppSettings.shared.autoUpdateEnabled == true`, télécharge et installe automatiquement.
    public func checkForUpdates(automatic: Bool) async {
        if !automatic {
            showingUpdateSheet = true
            state = .checking
        }

        do {
            var request = URLRequest(url: Self.latestReleaseAPIURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("MacVise/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 30

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if !automatic { state = .error("Réponse réseau invalide.") }
                return
            }
            if http.statusCode == 404 {
                if !automatic { state = .upToDate(currentVersion) }
                return
            }
            guard (200...299).contains(http.statusCode) else {
                if !automatic { state = .error("GitHub a répondu avec le code \(http.statusCode).") }
                return
            }

            let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: data)
            self.latestRelease = release

            if Self.isNewerVersion(release.cleanVersion, than: currentVersion) {
                let notes = (release.body?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? release.body!
                    : "Nouvelle version \(release.cleanVersion) disponible."
                self.state = .available(version: release.cleanVersion, notes: notes)
                self.showingUpdateSheet = true

                // Mise à jour 100 % automatique au lancement si activée et qu'un .zip est dispo !
                if automatic && AppSettings.shared.autoUpdateEnabled && release.zipAsset != nil {
                    startDownloadAndInstall()
                }
            } else {
                if !automatic {
                    self.state = .upToDate(currentVersion)
                }
            }
        } catch {
            if !automatic {
                self.state = .error("Impossible de vérifier les mises à jour : \(error.localizedDescription)")
            }
        }
    }

    public func startDownloadAndInstall() {
        guard let release = latestRelease else { return }

        // S'il n'y a pas de .zip mais un .dmg, on ouvre directement le téléchargement dans le navigateur
        guard let zipAsset = release.zipAsset, let url = URL(string: zipAsset.browser_download_url) else {
            if let dmg = release.dmgAsset, let dmgURL = URL(string: dmg.browser_download_url) {
                NSWorkspace.shared.open(dmgURL)
                showingUpdateSheet = false
            } else if let page = release.html_url, let pageURL = URL(string: page) {
                NSWorkspace.shared.open(pageURL)
                showingUpdateSheet = false
            } else {
                state = .error("Aucun fichier de mise à jour (.zip ou .dmg) trouvé dans cette release.")
            }
            return
        }

        let version = release.cleanVersion
        let expectedSHA = release.expectedZipSHA256
        let expectedTotal = Double(zipAsset.size ?? 0)

        // Sécurité Auto-Updater : HTTPS GitHub officiel + SHA-256 obligatoire !
        guard SSHSecurityValidator.isTrustedUpdateURL(url) else {
            state = .error("Sécurité : URL de mise à jour non autorisée (\(url.host ?? "inconnue")).")
            return
        }
        guard let mandatorySHA = expectedSHA, mandatorySHA.count == 64 else {
            state = .error("Sécurité : empreinte SHA-256 manquante dans la release GitHub. Mise à jour bloquée.")
            return
        }

        downloadTask?.cancel()
        let appVer = self.currentVersion

        downloadTask = Task { [weak self] in
            guard let self = self else { return }
            self.state = .downloading(version: version, progress: 0, downloadedMB: 0, totalMB: expectedTotal / 1_048_576.0)

            let workDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("MacVise_Update_\(UUID().uuidString)", isDirectory: true)
            let zipPath = workDir.appendingPathComponent("MacVise-Universal.zip")
            let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)

            do {
                try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
                SSHSecurityValidator.restrictPermissions(path: workDir.path, isDirectory: true)

                // Téléchargement haute vitesse natif via curl (évite la boucle octet-par-octet lente sur Intel et gère les redirections GitHub + retry)
                let totalBytes = expectedTotal
                let (dlOK, dlErr): (Bool, String) = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let proc = Process()
                        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                        proc.arguments = [
                            "-L", "--fail", "--silent", "--show-error",
                            "--proto", "=https",
                            "--connect-timeout", "30",
                            "--max-time", "600",
                            "--retry", "2",
                            "-A", "MacVise/\(appVer)",
                            "-o", zipPath.path,
                            url.absoluteString
                        ]
                        let errPipe = Pipe()
                        proc.standardOutput = Pipe()
                        proc.standardError = errPipe

                        do {
                            try proc.run()
                            while proc.isRunning {
                                if let attrs = try? FileManager.default.attributesOfItem(atPath: zipPath.path),
                                   let sz = attrs[.size] as? Int64 {
                                    let dl = Double(sz)
                                    let prog = totalBytes > 0 ? min(0.99, dl / totalBytes) : 0.0
                                    Task { @MainActor [weak self] in
                                        self?.state = .downloading(
                                            version: version,
                                            progress: prog,
                                            downloadedMB: dl / 1_048_576.0,
                                            totalMB: max(dl, totalBytes) / 1_048_576.0
                                        )
                                    }
                                }
                                Thread.sleep(forTimeInterval: 0.15)
                            }
                            proc.waitUntilExit()
                            let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            cont.resume(returning: (proc.terminationStatus == 0, errStr))
                        } catch {
                            cont.resume(returning: (false, error.localizedDescription))
                        }
                    }
                }

                if Task.isCancelled { return }
                guard dlOK else {
                    try? FileManager.default.removeItem(at: workDir)
                    self.state = .error("Téléchargement échoué : \(dlErr.isEmpty ? "erreur réseau" : dlErr)")
                    return
                }

                // Vérification SHA-256 obligatoire en arrière-plan
                let digest: String = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async {
                        if let data = try? Data(contentsOf: zipPath) {
                            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                            cont.resume(returning: hash)
                        } else {
                            cont.resume(returning: "")
                        }
                    }
                }
                guard digest.lowercased() == mandatorySHA.lowercased() else {
                    try? FileManager.default.removeItem(at: workDir)
                    self.state = .error("Échec de vérification d'intégrité SHA-256. Mise à jour annulée par sécurité.")
                    return
                }

                self.state = .installing(version: version)

                // Extraction propre via ditto en arrière-plan (ne bloque jamais le thread UI)
                let dittoStatus: Int32 = await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let ditto = Process()
                        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                        ditto.arguments = ["-xk", zipPath.path, extractDir.path]
                        do {
                            try ditto.run()
                            ditto.waitUntilExit()
                            cont.resume(returning: ditto.terminationStatus)
                        } catch {
                            cont.resume(returning: -1)
                        }
                    }
                }

                guard dittoStatus == 0 else {
                    try? FileManager.default.removeItem(at: workDir)
                    self.state = .error("Impossible de décompresser la mise à jour.")
                    return
                }

                let newAppURL = extractDir.appendingPathComponent("MacVise.app")
                let newExecURL = newAppURL.appendingPathComponent("Contents/MacOS/MacVise")
                guard FileManager.default.fileExists(atPath: newExecURL.path) else {
                    try? FileManager.default.removeItem(at: workDir)
                    self.state = .error("Archive invalide : MacVise.app introuvable.")
                    return
                }

                // Retirer la quarantaine sur la nouvelle version extraite (en arrière-plan)
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let xattr = Process()
                        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
                        xattr.arguments = ["-cr", newAppURL.path]
                        try? xattr.run()
                        xattr.waitUntilExit()
                        cont.resume()
                    }
                }

                // Emplacement actuel de MacVise.app
                let currentAppPath = Bundle.main.bundlePath
                guard currentAppPath.hasSuffix(".app") else {
                    self.state = .error("Impossible de déterminer l'emplacement du bundle .app.")
                    return
                }

                // Script totalement détaché : attend la fermeture (max 5s), remplace MacVise.app, relance et nettoie /tmp
                let pid = ProcessInfo.processInfo.processIdentifier
                let escapedNew = newAppURL.path.replacingOccurrences(of: "'", with: "'\\''")
                let escapedDest = currentAppPath.replacingOccurrences(of: "'", with: "'\\''")
                let escapedWork = workDir.path.replacingOccurrences(of: "'", with: "'\\''")

                let script = """
                for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
                    kill -0 \(pid) 2>/dev/null || break
                    sleep 0.15
                done
                rm -rf '\(escapedDest).old' 2>/dev/null || true
                if mv '\(escapedDest)' '\(escapedDest).old' && mv '\(escapedNew)' '\(escapedDest)'; then
                    rm -rf '\(escapedDest).old' 2>/dev/null || true
                else
                    mv '\(escapedDest).old' '\(escapedDest)' 2>/dev/null || true
                fi
                /usr/bin/xattr -cr '\(escapedDest)' 2>/dev/null || true
                /usr/bin/open -n '\(escapedDest)'
                rm -rf '\(escapedWork)' 2>/dev/null || true
                """

                let scriptFile = workDir.appendingPathComponent("apply_update.sh")
                try script.write(to: scriptFile, atomically: true, encoding: .utf8)

                let helper = Process()
                helper.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
                helper.arguments = ["/bin/sh", scriptFile.path]
                helper.standardInput = FileHandle.nullDevice
                helper.standardOutput = FileHandle.nullDevice
                helper.standardError = FileHandle.nullDevice
                try helper.run()

                // Quitter immédiatement (NSApp.terminate peut être bloqué par une sheet modale SwiftUI !)
                self.showingUpdateSheet = false
                try? await Task.sleep(nanoseconds: 150_000_000)
                exit(0)
            } catch {
                if !Task.isCancelled {
                    try? FileManager.default.removeItem(at: workDir)
                    self.state = .error("Erreur pendant la mise à jour : \(error.localizedDescription)")
                }
            }
        }
    }

    public func cancel() {
        downloadTask?.cancel()
        downloadTask = nil
        showingUpdateSheet = false
    }

    // MARK: - Helpers testables

    public nonisolated static func normalizeVersion(_ raw: String) -> String {
        var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.lowercased().hasPrefix("v") {
            v = String(v.dropFirst())
        }
        return v
    }

    public nonisolated static func isNewerVersion(_ remote: String, than local: String) -> Bool {
        let rParts = normalizeVersion(remote).split(separator: ".").map { Int($0) ?? 0 }
        let lParts = normalizeVersion(local).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(rParts.count, lParts.count)
        for i in 0..<count {
            let r = i < rParts.count ? rParts[i] : 0
            let l = i < lParts.count ? lParts[i] : 0
            if r > l { return true }
            if r < l { return false }
        }
        return false
    }

    public nonisolated static func extractSHA256(from text: String) -> String? {
        let pattern = #"(?i)sha256\s*[:=]\s*([a-f0-9]{64})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range]).lowercased()
    }
}
