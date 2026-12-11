import AppKit
import SwiftUI

/// Détecteur centralisé des déclencheurs d'Easter Eggs (testable unitairement)
public enum EasterEggTrigger {
    public static let hackerKeywords: Set<String> = [
        "hacktheplanet",
        "42",
        "mainframe",
        "gibson",
        "matrix"
    ]

    public static let marsKeywords: Set<String> = [
        "mars",
        "nasa",
        "apollo",
        "space"
    ]

    public static func isMarsTrigger(_ rawHost: String) -> Bool {
        let normalized = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return marsKeywords.contains(normalized)
    }

    public static let marsReplies: [String] = [
        "🤖 Perseverance : « Reçu 5/5 ! J'ai encore les roues pleines de poussière rouge. »",
        "📡 Houston : « On a trouvé un vieux câble RJ45 Cat5 dans le cratère Jezero ! » 🔌",
        "🛸 Alerte Radar : « Objet non identifié repéré… ah non, c'est juste un caillou. »",
        "🌡️ Météo Mars : « -63 °C, léger vent solaire. Pense à ta petite laine ! »",
        "📶 Wi-Fi Martien : « Mot de passe récupéré : 'redplanet42' (1 barre de réseau). »",
        "📸 Perseverance : « Selfie envoyé vers la Terre — arrivée prévue dans 14 min 22 s ! »"
    ]

    public static func isHackerTrigger(_ rawHost: String) -> Bool {
        let normalized = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hackerKeywords.contains(normalized)
    }

    public static let momQuotes: [String] = [
        "\"T'as pensé à manger des légumes ce midi ? Pas que des pâtes j'espère !\" 🥦🍝",
        "\"Prends une veste en sortant, le vent est traître aujourd'hui !\" 🧥🌬️",
        "\"J'ai cliqué sur un bouton et Internet a disparu sur l'ordi du salon, tu pourras regarder ?\" 🖥️😅",
        "\"Arrête de pirater la NASA et appelle ta mère, ça fait 3 jours !\" 📞❤️",
        "\"Éteins ton terminal le soir, ça laisse la lumière allumée pour rien !\" 💡💻",
        "\"J'ai fait ton plat préféré ce week-end, ramène tes Tupperware vides !\" 🍲✨",
        "\"Bois de l'eau, le café c'est pas de l'hydratation Jordan !\" 💧☕",
        "\"Fais attention aux virus sur tes serveurs, mets-lui bien son écharpe !\" 🧣🛡️",
        "\"Range un peu ton bureau, on dirait un datacenter de la CIA !\" 🗂️😂",
        "\"Bisous mon chéri, je suis trop fière de toi même si je comprends rien à tes écrans verts !\" 💕🟢"
    ]
}

// MARK: - Easter Egg #4 : Mode Hacker Hollywood Années 90

@MainActor
public final class HackerSequenceModel: ObservableObject {
    @Published public var visibleLogs: [String] = []
    @Published public var progress: Double = 0.0
    @Published public var accessGranted: Bool = false
    @Published public var blinkOn: Bool = true
    @Published public var hexStream: String = ""

    private var task: Task<Void, Never>?
    private var blinkTask: Task<Void, Never>?

    private let scriptLines: [String] = [
        "[00:00.01] INITIALIZING MACVISE OVERDRIVE v9000.42...",
        "[00:00.28] TARGET ACQUIRED: GIBSON_MAINFRAME // PORT 31337",
        "[00:00.55] BOUNCING SSH TUNNEL VIA 14 SATELLITES (TOKYO -> ZURICH -> AREA 51)...",
        "[00:00.90] BYPASSING QUANTUM FIREWALL [AES-8192-ULTRA-TURBO]...",
        "[00:01.30] INJECTING POLYMORPHIC RUBBER-DUCKY PAYLOAD 🦆...",
        "[00:01.70] WARNING: COUNTER-TRACE DETECTED! DEPLOYING DEFLECTOR SHIELDS...",
        "[00:02.05] CRACKING ROOT PASSWORD... TRYING 'password123'... FAILED.",
        "[00:02.40] TRYING '42_coffee_plz'... BINGO!! HASH MATCHED!",
        "[00:02.80] MOUNTING /dev/matrix -> /Volumes/TopSecret [OK]",
        "[00:03.10] DOWNLOADING ALL CAT MEMES FROM PENTAGON... 100%",
        "[00:03.35] >>> ROOT SHELL OBTAINED — WELCOME BACK, ELITE HACKER <<<"
    ]

    public init() {}

    public func start() {
        stop()
        visibleLogs = []
        progress = 0.0
        accessGranted = false
        hexStream = Self.randomHexBlock()

        task = Task { [weak self] in
            guard let self = self else { return }
            let total = self.scriptLines.count
            for (idx, line) in self.scriptLines.enumerated() {
                if Task.isCancelled { return }
                self.visibleLogs.append(line)
                self.progress = Double(idx + 1) / Double(total)
                self.hexStream = Self.randomHexBlock()
                NSSound(named: NSSound.Name("Tink"))?.play()
                try? await Task.sleep(nanoseconds: 290_000_000)
            }
            if Task.isCancelled { return }
            self.accessGranted = true
            NSSound(named: NSSound.Name("Glass"))?.play()
            try? await Task.sleep(nanoseconds: 180_000_000)
            NSSound(named: NSSound.Name("Hero"))?.play()

            self.blinkTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    guard let self = self else { return }
                    self.blinkOn.toggle()
                }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        blinkTask?.cancel()
        blinkTask = nil
    }

    private static func randomHexBlock() -> String {
        let chars = Array("0123456789ABCDEF")
        var out = ""
        for i in 0..<48 {
            out.append(chars.randomElement() ?? "F")
            if (i + 1) % 2 == 0 && i < 47 { out.append(" ") }
        }
        return out
    }
}

public struct HackerHollywoodView: View {
    @StateObject private var model = HackerSequenceModel()
    let targetLabel: String
    let onClose: () -> Void

    public init(targetLabel: String, onClose: @escaping () -> Void) {
        self.targetLabel = targetLabel
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 12) {
                // Header rétro CRT
                HStack {
                    Text("● MACVISE // HOLLYWOOD MAINFRAME UPLINK")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(red: 0.15, green: 1.0, blue: 0.35))
                    Spacer()
                    Text("TARGET: \(targetLabel.uppercased())")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.yellow)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.yellow.opacity(0.15))
                        .cornerRadius(4)
                }

                Text(model.hexStream)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Color.green.opacity(0.55))
                    .lineLimit(1)

                Divider()
                    .background(Color.green.opacity(0.6))

                // Logs qui défilent
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(model.visibleLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(
                                    line.contains("WARNING") ? .orange :
                                    (line.contains(">>>") ? .yellow : Color(red: 0.2, green: 0.98, blue: 0.38))
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                }
                .background(Color(red: 0.02, green: 0.07, blue: 0.02))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.green.opacity(0.5), lineWidth: 1)
                )
                .frame(height: 230)

                // Barre de progression décryptage
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(model.accessGranted ? "DECRYPTION COMPLETE" : "DECRYPTING MAINFRAME...")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                        Spacer()
                        Text("\(Int(model.progress * 100))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                    }
                    ProgressView(value: model.progress)
                        .tint(.green)
                }

                // Bannière ACCESS GRANTED clignotante
                if model.accessGranted {
                    HStack {
                        Spacer()
                        VStack(spacing: 4) {
                            Text("[  ACCESS GRANTED — MAINFRAME BREACHED  ]")
                                .font(.system(size: 16, weight: .black, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(model.blinkOn ? Color(red: 0.2, green: 1.0, blue: 0.35) : Color.yellow)
                                .cornerRadius(4)
                            Text("🕶️  Bienvenue Agent. N'oublie pas d'effacer tes traces (et de boire un café).")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(Color(red: 0.55, green: 1.0, blue: 0.65))
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }

                HStack {
                    Text("Easter Egg #4 — Mode Hacker Hollywood 🎬")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(Color.green.opacity(0.5))
                    Spacer()
                    Button(action: {
                        model.stop()
                        onClose()
                    }) {
                        Text("Déconnecter du Mainframe")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Color(red: 0.2, green: 0.95, blue: 0.35))
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
        }
        .frame(width: 640, height: 460)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

// MARK: - Fenêtre "À propos de MacVise" + Easter Egg #5 (5 clics en bas à gauche -> "Coucou Jordan, c'est maman !")

@MainActor
public final class AboutViewModel: ObservableObject {
    @Published public var secretTapCount: Int = 0
    @Published public var momModeUnlocked: Bool = false
    @Published public var quoteIndex: Int = 0
    @Published public var floatingPhase: Bool = false

    private var lastTapDate: Date = .distantPast

    public init() {}

    public func registerBottomLeftTap() {
        let now = Date()
        if now.timeIntervalSince(lastTapDate) > 4.0 {
            secretTapCount = 0
        }
        lastTapDate = now
        secretTapCount += 1

        if secretTapCount >= 5 {
            secretTapCount = 0
            quoteIndex = 0
            momModeUnlocked = true
            NSSound(named: NSSound.Name("Funk"))?.play()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.floatingPhase.toggle()
            }
        }
    }

    public func nextMomQuote() {
        quoteIndex = (quoteIndex + 1) % EasterEggTrigger.momQuotes.count
        floatingPhase.toggle()
        NSSound(named: NSSound.Name("Pop"))?.play()
    }

    public var currentQuote: String {
        EasterEggTrigger.momQuotes[quoteIndex % EasterEggTrigger.momQuotes.count]
    }
}

public struct AboutMacViseView: View {
    @StateObject private var vm = AboutViewModel()
    let onClose: () -> Void

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            if vm.momModeUnlocked {
                momEasterEggView
            } else {
                standardAboutView
            }

            // Zone secrète en bas à gauche : 5 clics rapides débloquent l'Easter Egg #5 !
            if !vm.momModeUnlocked {
                Color.clear
                    .frame(width: 56, height: 56)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        vm.registerBottomLeftTap()
                    }
            }
        }
        .frame(width: 480, height: vm.momModeUnlocked ? 470 : 370)
    }

    private var standardAboutView: some View {
        VStack(spacing: 14) {
            Spacer().frame(height: 8)

            if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png")
                ?? Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
               let nsImg = NSImage(contentsOf: iconURL) {
                Image(nsImage: nsImg)
                    .resizable()
                    .frame(width: 82, height: 82)
                    .cornerRadius(16)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            } else {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 56))
                    .foregroundColor(.accentColor)
            }

            VStack(spacing: 4) {
                Text("MacVise")
                    .font(.title)
                    .fontWeight(.bold)
                Text("Version \(UpdateManager.shared.currentVersion) — Édition Native macOS")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            Text("Client SSH, Explorateur SFTP double volet ultra-rapide, Console VT100 multi-onglets, Tunnels SOCKS5 / C2S / S2C & Trousseau macOS.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)

            VStack(alignment: .leading, spacing: 5) {
                Label("Multiplexage SSH ControlMaster & Reconnexion auto", systemImage: "bolt.fill")
                Label("Vérification Host Key SHA-256 & Clés Ed25519", systemImage: "lock.shield.fill")
                Label("Interface multilingue (FR / EN / ES / DE) & Thèmes", systemImage: "paintpalette.fill")
            }
            .font(.caption)
            .padding(12)
            .background(Color(NSColor.controlBackgroundColor))
            .cornerRadius(8)

            Spacer()

            HStack {
                Text("© 2026 MacVise")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.leading, 8)
                Spacer()
                Button("Fermer") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }

    private var momEasterEggView: some View {
        VStack(spacing: 12) {
            // Bannière ultra drôle façon alerte critique SSH
            HStack(spacing: 8) {
                Text("🚨")
                Text("ALERTE PRIORITAIRE — SERVEUR DE MAMAN")
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundColor(.white)
                Text("🚨")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                LinearGradient(
                    colors: [Color.pink, Color.purple],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .cornerRadius(8)

            // Message principal
            VStack(spacing: 6) {
                Text("💐 ❤️ 😘 💐")
                    .font(.title2)
                    .scaleEffect(vm.floatingPhase ? 1.08 : 0.95)
                    .animation(.easeInOut(duration: 0.6), value: vm.floatingPhase)

                Text("Coucou Jordan, c'est maman ! ❤️")
                    .font(.title2)
                    .fontWeight(.heavy)
                    .foregroundColor(.pink)
                    .multilineTextAlignment(.center)

                Text("Connexion SSH directe sur ton cœur — Port 22 (priorité absolue, mot de passe refusé : je suis ta mère !)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            // Faux logs "Maman-OS" façon terminal SSH
            VStack(alignment: .leading, spacing: 4) {
                Text("maman@maison:~$ ssh -p 22 jordan@macbook-pro --force-bisou")
                    .foregroundColor(.pink)
                    .fontWeight(.bold)
                Text("[OK]   Authentification par livret de famille validée ✅")
                    .foregroundColor(.green)
                Text("[WARN] Niveau de légumes détecté : CRITIQUEMENT BAS 🥦")
                    .foregroundColor(.orange)
                Text("[INFO] Température extérieure : mets une petite laine ! 🧥")
                    .foregroundColor(.cyan)
                Text("[PING] 64 bytes from maman : \"Tu viens manger dimanche ?\" 🍰")
                    .foregroundColor(.yellow)
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.09, green: 0.07, blue: 0.12))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.pink.opacity(0.6), lineWidth: 1.5)
            )
            .cornerRadius(8)

            // Citation culte rotative de maman
            VStack(spacing: 4) {
                Text("💌 Message du jour de Maman :")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(.pink)
                Text(vm.currentQuote)
                    .font(.callout)
                    .fontWeight(.medium)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(Color.pink.opacity(0.12))
            .cornerRadius(8)

            Spacer(minLength: 4)

            HStack {
                Button(action: { vm.nextMomQuote() }) {
                    Label("Encore un conseil de maman 💐", systemImage: "heart.text.square.fill")
                }
                .controlSize(.regular)

                Spacer()

                Button(action: {
                    NSSound(named: NSSound.Name("Glass"))?.play()
                    onClose()
                }) {
                    Text("Oui maman, promis ! 😅❤️")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
    }
}

// MARK: - Easter Egg #6 : Connexion SSH vers Mars (Perseverance Rover) 🚀

@MainActor
public final class MarsRoverModel: ObservableObject {
    @Published public var pingCount: Int = 1
    @Published public var replyIndex: Int = 0
    @Published public var pulse: Bool = false

    public init() {}

    public var currentReply: String {
        EasterEggTrigger.marsReplies[replyIndex % EasterEggTrigger.marsReplies.count]
    }

    public func sendPing() {
        pingCount += 1
        replyIndex = (replyIndex + 1) % EasterEggTrigger.marsReplies.count
        pulse.toggle()
        NSSound(named: NSSound.Name("Ping"))?.play()
    }
}

public struct MarsRoverView: View {
    @StateObject private var model = MarsRoverModel()
    let onClose: () -> Void

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.03, green: 0.04, blue: 0.10), Color(red: 0.12, green: 0.04, blue: 0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 14) {
                HStack {
                    Text("🚀 MACVISE DEEP-SPACE SSH // MARS UPLINK")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundColor(.orange)
                    Spacer()
                    Text("LATENCE : 14m 22s")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.yellow)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.2))
                        .cornerRadius(4)
                }

                // Planète Mars animée
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color.orange, Color.red, Color(red: 0.35, green: 0.07, blue: 0.04)],
                                center: .topLeading,
                                startRadius: 8,
                                endRadius: 55
                            )
                        )
                        .frame(width: 82, height: 82)
                        .shadow(color: .orange.opacity(0.65), radius: model.pulse ? 18 : 10)
                        .scaleEffect(model.pulse ? 1.06 : 1.0)
                        .animation(.easeInOut(duration: 0.35), value: model.pulse)
                    Text("🛸")
                        .font(.title2)
                        .offset(x: 42, y: -26)
                }

                // Télémétrie SSH Mars
                VStack(alignment: .leading, spacing: 5) {
                    Text("root@terre:~$ ssh -p 22 perseverance@mars.nasa.gov")
                        .foregroundColor(.orange)
                        .fontWeight(.bold)
                    Text("[OK]   Connexion laser Terre ↔ Cratère Jezero établie (225 M km)")
                        .foregroundColor(.green)
                    Text("[INFO] Température : -63 °C  |  Batterie Plutonium RTG : 98 % ☢️")
                        .foregroundColor(.cyan)
                    Text("[PING] #\(model.pingCount) — 64 bytes from mars.nasa.gov : ttl=255 time=862000 ms")
                        .foregroundColor(.yellow)
                }
                .font(.system(size: 11, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.65))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.55), lineWidth: 1))
                .cornerRadius(8)

                // Réponse du Rover
                Text(model.currentReply)
                    .font(.callout)
                    .fontWeight(.medium)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color.orange.opacity(0.16))
                    .cornerRadius(8)

                HStack {
                    Button(action: { model.sendPing() }) {
                        Label("Envoyer un bip au Rover 📡", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .controlSize(.regular)

                    Spacer()

                    Button("Retour sur Terre 🌍") {
                        onClose()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
        }
        .frame(width: 540, height: 420)
        .onAppear { NSSound(named: NSSound.Name("Submarine"))?.play() }
    }
}
