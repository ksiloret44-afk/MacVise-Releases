import AppKit
import Combine
import SwiftUI

// MARK: - Compteur de clics secrets réutilisable (logo, version, onglet Transferts...)

@MainActor
public final class SecretTapCounter: ObservableObject {
    public let required: Int
    public let window: TimeInterval
    @Published public private(set) var count: Int = 0
    private var lastTap: Date = .distantPast

    public init(required: Int, window: TimeInterval = 3.0) {
        self.required = required
        self.window = window
    }

    /// Retourne true quand le nombre de clics rapides requis est atteint
    @discardableResult
    public func tap(now: Date = Date()) -> Bool {
        if now.timeIntervalSince(lastTap) > window { count = 0 }
        lastTap = now
        count += 1
        if count >= required {
            count = 0
            return true
        }
        return false
    }
}

// MARK: - Easter Egg #1b : Konami Code (↑ ↑ ↓ ↓ ← → ← → B A)

@MainActor
public final class KonamiDetector: ObservableObject {
    public static let shared = KonamiDetector()

    public enum Key: Equatable { case up, down, left, right, b, a, other }
    public static let sequence: [Key] = [.up, .up, .down, .down, .left, .right, .left, .right, .b, .a]

    /// Incrémenté à chaque Konami Code réussi (observé par les fenêtres)
    @Published public private(set) var triggerCount: Int = 0
    private var recent: [Key] = []
    private var monitor: Any?

    public init() {}

    public func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let key: Key
            switch event.keyCode {
            case 126: key = .up
            case 125: key = .down
            case 123: key = .left
            case 124: key = .right
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "b": key = .b
                case "a": key = .a
                default: key = .other
                }
            }
            MainActor.assumeIsolated {
                KonamiDetector.shared.feed(key)
            }
            return event // On ne consomme jamais la touche
        }
    }

    @discardableResult
    public func feed(_ key: Key) -> Bool {
        recent.append(key)
        if recent.count > Self.sequence.count {
            recent.removeFirst(recent.count - Self.sequence.count)
        }
        if recent == Self.sequence {
            recent.removeAll()
            triggerCount += 1
            return true
        }
        return false
    }
}

// MARK: - Easter Egg #1 : Pluie de code Matrix

@MainActor
public final class MatrixRainModel: ObservableObject {
    public struct Column {
        var head: Double
        var speed: Double
        var chars: [Character]
    }

    @Published public private(set) var columns: [Column] = []
    @Published public private(set) var elapsed: Double = 0
    public let trailLength = 16
    public let duration: Double = 15

    private var rows: Int = 40
    private var timer: Timer?
    private static let glyphs = Array("ｱｲｳｴｵｶｷｸｹｺｻｼｽｾｿﾀﾁﾂﾃﾄﾅﾆﾇﾈﾉﾊﾋﾌﾍﾎﾏﾐﾑﾒﾓﾔﾕﾖﾗﾘﾙﾚﾛﾜﾝ0123456789MACVISE$#@%&")

    public var onFinished: (() -> Void)?

    public init() {}

    public func configure(columnsCount: Int, rows: Int) {
        guard columnsCount != columns.count || rows != self.rows else { return }
        self.rows = max(10, rows)
        columns = (0..<max(1, columnsCount)).map { _ in
            Column(
                head: Double.random(in: -Double(self.rows)...0),
                speed: Double.random(in: 0.35...1.1),
                chars: (0..<self.rows + trailLength).map { _ in Self.glyphs.randomElement()! }
            )
        }
    }

    public func start() {
        stop()
        elapsed = 0
        NSSound(named: NSSound.Name("Submarine"))?.play()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.step() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        elapsed += 1.0 / 24.0
        for i in columns.indices {
            columns[i].head += columns[i].speed
            if columns[i].head - Double(trailLength) > Double(rows) {
                columns[i].head = Double.random(in: -10...0)
                columns[i].speed = Double.random(in: 0.35...1.1)
            }
            // Quelques glyphes qui mutent en permanence
            if Int.random(in: 0..<4) == 0 {
                let idx = Int.random(in: 0..<columns[i].chars.count)
                columns[i].chars[idx] = Self.glyphs.randomElement()!
            }
        }
        if elapsed >= duration {
            stop()
            onFinished?()
        }
    }
}

public struct MatrixRainOverlay: View {
    @StateObject private var model = MatrixRainModel()
    let onClose: () -> Void
    private let cell: CGFloat = 16

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    public var body: some View {
        GeometryReader { geo in
            let cols = model.columns
            let trail = model.trailLength
            let cellSize = cell
            ZStack {
                Color.black.opacity(0.88)

                Canvas { ctx, _ in
                    for (x, col) in cols.enumerated() {
                        let headRow = Int(col.head)
                        for t in 0..<trail {
                            let row = headRow - t
                            guard row >= 0, row < col.chars.count else { continue }
                            let fade = 1.0 - Double(t) / Double(trail)
                            let color: Color = (t == 0)
                                ? Color(red: 0.85, green: 1.0, blue: 0.9)
                                : Color(red: 0.1, green: 1.0, blue: 0.3).opacity(fade)
                            let txt = Text(String(col.chars[row]))
                                .font(.system(size: 14, weight: t == 0 ? .bold : .regular, design: .monospaced))
                                .foregroundColor(color)
                            ctx.draw(txt, at: CGPoint(x: CGFloat(x) * cellSize + cellSize / 2,
                                                      y: CGFloat(row) * cellSize + cellSize / 2))
                        }
                    }
                }

                VStack {
                    Spacer()
                    VStack(spacing: 6) {
                        Text("Wake up, Neo... MacVise has you. 🐇")
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(red: 0.3, green: 1.0, blue: 0.45))
                            .shadow(color: .green, radius: 8)
                        Text("Easter Egg #1 — Clique n'importe où ou appuie sur Échap pour sortir de la Matrice")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color.green.opacity(0.7))
                    }
                    .padding(14)
                    .background(Color.black.opacity(0.75))
                    .cornerRadius(10)
                    .padding(.bottom, 40)
                }

                Button("") { close() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .frame(width: 0, height: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .onAppear {
                model.configure(columnsCount: Int(geo.size.width / cellSize) + 1,
                                rows: Int(geo.size.height / cellSize) + 1)
                model.onFinished = { onClose() }
                model.start()
            }
            .onChange(of: geo.size) { newSize in
                model.configure(columnsCount: Int(newSize.width / cellSize) + 1,
                                rows: Int(newSize.height / cellSize) + 1)
            }
        }
        .ignoresSafeArea()
        .onDisappear { model.stop() }
    }

    private func close() {
        model.stop()
        onClose()
    }
}

// MARK: - Easter Egg #3 : Snake SSH 🐍 (mini-jeu caché)

public struct GridPoint: Hashable, Sendable {
    public var x: Int
    public var y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}

public enum SnakeDirection: Sendable {
    case up, down, left, right
    var isHorizontal: Bool { self == .left || self == .right }
}

@MainActor
public final class SnakeGameModel: ObservableObject {
    public let cols: Int
    public let rows: Int

    @Published public private(set) var snake: [GridPoint] = []
    @Published public private(set) var food: GridPoint = GridPoint(x: 0, y: 0)
    @Published public private(set) var score: Int = 0
    @Published public private(set) var isGameOver: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var bestScore: Int = UserDefaults.standard.integer(forKey: "MacViseSnakeBest")

    private var direction: SnakeDirection = .right
    private var pendingDirection: SnakeDirection = .right
    private var timer: Timer?
    private var keyMonitor: Any?

    public static let foodLabels = ["📦", "🔑", "🍪", "☕", "💾", "🐧"]
    @Published public private(set) var foodLabel: String = "📦"

    public init(cols: Int = 24, rows: Int = 16) {
        self.cols = cols
        self.rows = rows
        reset()
    }

    public func reset() {
        let mid = GridPoint(x: cols / 2, y: rows / 2)
        snake = [mid, GridPoint(x: mid.x - 1, y: mid.y), GridPoint(x: mid.x - 2, y: mid.y)]
        direction = .right
        pendingDirection = .right
        score = 0
        isGameOver = false
        isPaused = false
        spawnFood()
    }

    public func turn(_ dir: SnakeDirection) {
        // Interdit le demi-tour direct
        if dir.isHorizontal != direction.isHorizontal {
            pendingDirection = dir
        }
    }

    public func togglePause() {
        guard !isGameOver else { return }
        isPaused.toggle()
    }

    /// Fait avancer le serpent d'une case (publique pour les tests)
    public func tick() {
        guard !isGameOver, !isPaused, let head = snake.first else { return }
        direction = pendingDirection
        var next = head
        switch direction {
        case .up: next.y -= 1
        case .down: next.y += 1
        case .left: next.x -= 1
        case .right: next.x += 1
        }

        let hitsWall = next.x < 0 || next.y < 0 || next.x >= cols || next.y >= rows
        let willEat = (next == food)
        let body = willEat ? snake : Array(snake.dropLast())
        if hitsWall || body.contains(next) {
            isGameOver = true
            if score > bestScore {
                bestScore = score
                UserDefaults.standard.set(score, forKey: "MacViseSnakeBest")
            }
            NSSound(named: NSSound.Name("Basso"))?.play()
            return
        }

        snake.insert(next, at: 0)
        if willEat {
            score += 10
            NSSound(named: NSSound.Name("Pop"))?.play()
            spawnFood()
        } else {
            snake.removeLast()
        }
    }

    /// Place la nourriture à une position précise (utile pour les tests)
    public func placeFood(at p: GridPoint) {
        food = p
    }

    private func spawnFood() {
        let occupied = Set(snake)
        var candidates: [GridPoint] = []
        for x in 0..<cols { for y in 0..<rows {
            let p = GridPoint(x: x, y: y)
            if !occupied.contains(p) { candidates.append(p) }
        } }
        food = candidates.randomElement() ?? GridPoint(x: 0, y: 0)
        foodLabel = Self.foodLabels.randomElement() ?? "📦"
    }

    public func startLoop() {
        stopLoop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.tick() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            var handled = true
            MainActor.assumeIsolated {
                switch event.keyCode {
                case 126: self.turn(.up)
                case 125: self.turn(.down)
                case 123: self.turn(.left)
                case 124: self.turn(.right)
                case 49: // Espace
                    if self.isGameOver { self.reset() } else { self.togglePause() }
                default:
                    handled = false
                }
            }
            return handled ? nil : event
        }
    }

    public func stopLoop() {
        timer?.invalidate()
        timer = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }
}

public struct SnakeGameView: View {
    @StateObject private var game = SnakeGameModel()
    let onClose: () -> Void
    private let cell: CGFloat = 20

    public init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    public var body: some View {
        let snake = game.snake
        let food = game.food
        let foodLabel = game.foodLabel
        let cellSize = cell
        let cols = game.cols
        let rows = game.rows

        VStack(spacing: 10) {
            HStack {
                Text("🐍 SNAKE SSH — root@macvise:~# ./snake")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(Color(red: 0.3, green: 1.0, blue: 0.45))
                Spacer()
                Text("Score \(game.score)  ·  Record \(game.bestScore)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(.yellow)
            }

            ZStack {
                Canvas { ctx, _ in
                    // Grille discrète
                    for x in 0...cols {
                        var p = Path()
                        p.move(to: CGPoint(x: CGFloat(x) * cellSize, y: 0))
                        p.addLine(to: CGPoint(x: CGFloat(x) * cellSize, y: CGFloat(rows) * cellSize))
                        ctx.stroke(p, with: .color(Color.green.opacity(0.06)), lineWidth: 1)
                    }
                    for y in 0...rows {
                        var p = Path()
                        p.move(to: CGPoint(x: 0, y: CGFloat(y) * cellSize))
                        p.addLine(to: CGPoint(x: CGFloat(cols) * cellSize, y: CGFloat(y) * cellSize))
                        ctx.stroke(p, with: .color(Color.green.opacity(0.06)), lineWidth: 1)
                    }
                    // Serpent
                    for (i, seg) in snake.enumerated() {
                        let rect = CGRect(x: CGFloat(seg.x) * cellSize + 1, y: CGFloat(seg.y) * cellSize + 1,
                                          width: cellSize - 2, height: cellSize - 2)
                        let shade = max(0.35, 1.0 - Double(i) * 0.03)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 4),
                                 with: .color(i == 0 ? Color(red: 0.6, green: 1.0, blue: 0.6)
                                                    : Color(red: 0.1, green: 0.85, blue: 0.3).opacity(shade)))
                    }
                    // Nourriture (paquet de données !)
                    ctx.draw(Text(foodLabel).font(.system(size: 15)),
                             at: CGPoint(x: CGFloat(food.x) * cellSize + cellSize / 2,
                                         y: CGFloat(food.y) * cellSize + cellSize / 2))
                }
                .frame(width: CGFloat(cols) * cellSize, height: CGFloat(rows) * cellSize)
                .background(Color(red: 0.02, green: 0.06, blue: 0.03))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.green.opacity(0.6), lineWidth: 1.5))

                if game.isGameOver {
                    VStack(spacing: 6) {
                        Text("CONNECTION RESET BY PEER 💥")
                            .font(.system(size: 18, weight: .black, design: .monospaced))
                            .foregroundColor(.red)
                        Text("Le serpent a mordu le firewall. Score : \(game.score)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.white)
                        Text("[Espace] pour se reconnecter")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.green)
                    }
                    .padding(16)
                    .background(Color.black.opacity(0.85))
                    .cornerRadius(8)
                } else if game.isPaused {
                    Text("⏸  PAUSE — [Espace] pour reprendre")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(.yellow)
                        .padding(12)
                        .background(Color.black.opacity(0.8))
                        .cornerRadius(8)
                }
            }

            HStack {
                Text("Flèches : diriger · Espace : pause/rejouer · Mange les paquets 📦🔑🍪 sans toucher les murs !")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(Color.green.opacity(0.65))
                Spacer()
                Button("Quitter (Échap)") {
                    game.stopLoop()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .background(Color.black)
        .onAppear { game.startLoop() }
        .onDisappear { game.stopLoop() }
    }
}
