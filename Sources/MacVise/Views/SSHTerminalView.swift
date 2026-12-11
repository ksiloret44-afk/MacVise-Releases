import AppKit
import SwiftUI

/// NSView natif haute performance pour l'affichage et la saisie du terminal SSH interactif
public final class TerminalCanvasView: NSView {
    public var session: SSHTerminalSession? {
        didSet {
            attachEmulatorCallback()
            updateTerminalSizeIfNeeded()
            needsDisplay = true
        }
    }

    public var theme: TerminalTheme = .obsidian {
        didSet {
            if theme != oldValue { needsDisplay = true }
        }
    }

    public var searchQuery: String = "" {
        didSet {
            if searchQuery != oldValue { needsDisplay = true }
        }
    }

    private var regularFont: NSFont
    private var boldFont: NSFont
    private var cellWidth: CGFloat
    private var cellHeight: CGFloat
    private var baselineOffset: CGFloat

    public var fontSize: CGFloat = 13 {
        didSet {
            let clamped = max(10, min(24, fontSize))
            if clamped != oldValue {
                applyFont(size: clamped)
            }
        }
    }

    private var defaultBgColor: NSColor { theme.bgColor }
    private var defaultFgColor: NSColor { theme.fgColor }
    private var cursorColor: NSColor { theme.cursorColor }
    private let selectionColor = NSColor(red: 0.25, green: 0.52, blue: 0.95, alpha: 0.38)
    private let searchHighlightColor = NSColor(red: 0.95, green: 0.75, blue: 0.15, alpha: 0.45)

    private var scrollOffset: Int = 0 // 0 = en bas (live), >0 = remonté dans l'historique
    private var colorCache: [UInt32: NSColor] = [:]

    // Sélection souris (en coordonnées de lignes visibles : row 0..rows-1, col 0..cols-1)
    private var selectionStart: (row: Int, col: Int)? = nil
    private var selectionEnd: (row: Int, col: Int)? = nil

    public override init(frame frameRect: NSRect) {
        let baseFont = NSFont(name: "Menlo", size: 13) ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let bFont = NSFont(name: "Menlo-Bold", size: 13) ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        self.regularFont = baseFont
        self.boldFont = bFont

        let sample = NSAttributedString(string: "W", attributes: [.font: baseFont])
        let size = sample.size()
        self.cellWidth = ceil(size.width)
        self.cellHeight = ceil(size.height + 2)
        self.baselineOffset = ceil(abs(baseFont.descender)) + 1

        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
    }

    private func applyFont(size: CGFloat) {
        let baseFont = NSFont(name: "Menlo", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let bFont = NSFont(name: "Menlo-Bold", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
        self.regularFont = baseFont
        self.boldFont = bFont
        let sample = NSAttributedString(string: "W", attributes: [.font: baseFont])
        let sz = sample.size()
        self.cellWidth = ceil(sz.width)
        self.cellHeight = ceil(sz.height + 2)
        self.baselineOffset = ceil(abs(baseFont.descender)) + 1
        updateTerminalSizeIfNeeded()
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var isFlipped: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTerminalSizeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.window?.makeFirstResponder(self)
            self.updateTerminalSizeIfNeeded()
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateTerminalSizeIfNeeded()
    }

    public override func layout() {
        super.layout()
        updateTerminalSizeIfNeeded()
    }

    private func attachEmulatorCallback() {
        session?.emulator.onUpdate = { [weak self] in
            guard let self = self else { return }
            if let maxScroll = self.session?.emulator.scrollback.count {
                self.scrollOffset = min(self.scrollOffset, maxScroll)
            }
            self.needsDisplay = true
        }
    }

    private func updateTerminalSizeIfNeeded() {
        guard let session = session else { return }
        // Ne JAMAIS redimensionner tant que la vue n'a pas encore sa vraie taille affichée
        guard bounds.width >= 150, bounds.height >= 60 else { return }
        let padX: CGFloat = 12
        let padY: CGFloat = 8
        let newCols = max(40, Int(floor((bounds.width - padX) / cellWidth)))
        let newRows = max(6, Int(floor((bounds.height - padY) / cellHeight)))
        if newCols != session.emulator.cols || newRows != session.emulator.rows {
            DispatchQueue.main.async { [weak session] in
                session?.resize(rows: newRows, cols: newCols)
            }
        }
    }

    private func nsColor(for rgb: UInt32, isFg: Bool) -> NSColor {
        if rgb == TerminalCell.defaultColor {
            return isFg ? defaultFgColor : defaultBgColor
        }
        if let cached = colorCache[rgb] {
            return cached
        }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        let color = NSColor(red: r, green: g, blue: b, alpha: 1.0)
        colorCache[rgb] = color
        return color
    }

    private func displayedRows(emulator: TerminalEmulator) -> [[TerminalCell]] {
        let sbCount = emulator.scrollback.count
        let clampedOffset = max(0, min(scrollOffset, sbCount))
        if clampedOffset == 0 {
            return emulator.grid
        }
        var result: [[TerminalCell]] = []
        result.reserveCapacity(emulator.rows)
        let startIndex = sbCount - clampedOffset
        for i in 0..<emulator.rows {
            let totalIdx = startIndex + i
            if totalIdx < sbCount {
                result.append(emulator.scrollback[totalIdx])
            } else {
                let gridRow = totalIdx - sbCount
                if gridRow < emulator.grid.count {
                    result.append(emulator.grid[gridRow])
                }
            }
        }
        return result
    }

    public override func draw(_ dirtyRect: NSRect) {
        defaultBgColor.setFill()
        dirtyRect.fill()

        guard let emulator = session?.emulator else { return }

        let padLeft: CGFloat = 6
        let padTop: CGFloat = 4
        let rowsToDraw = displayedRows(emulator: emulator)
        let isFocused = (window?.firstResponder === self)

        let selRange = normalizedSelection()
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        for (rIdx, rowCells) in rowsToDraw.enumerated() {
            let y = padTop + CGFloat(rIdx) * cellHeight
            if y + cellHeight < dirtyRect.minY || y > dirtyRect.maxY {
                continue
            }

            // Calcul des colonnes correspondant à la recherche sur cette ligne
            var matchedCols = Set<Int>()
            if !needle.isEmpty {
                let rowStr = String(rowCells.map { $0.char }).lowercased()
                let needleChars = Array(needle)
                let rowChars = Array(rowStr)
                if needleChars.count <= rowChars.count {
                    var start = 0
                    while start <= rowChars.count - needleChars.count {
                        var match = true
                        for k in 0..<needleChars.count {
                            if rowChars[start + k] != needleChars[k] {
                                match = false
                                break
                            }
                        }
                        if match {
                            for k in 0..<needleChars.count { matchedCols.insert(start + k) }
                            start += needleChars.count
                        } else {
                            start += 1
                        }
                    }
                }
            }

            // 1. Dessiner les fonds non par défaut + sélection + recherche
            for (cIdx, cell) in rowCells.enumerated() {
                let x = padLeft + CGFloat(cIdx) * cellWidth
                let bgRaw = cell.inverse ? cell.fg : cell.bg
                let isSelected = isCellSelected(row: rIdx, col: cIdx, range: selRange)

                if isSelected {
                    selectionColor.setFill()
                    NSRect(x: x, y: y, width: cellWidth, height: cellHeight).fill()
                } else if matchedCols.contains(cIdx) {
                    searchHighlightColor.setFill()
                    NSRect(x: x, y: y, width: cellWidth, height: cellHeight).fill()
                } else if bgRaw != TerminalCell.defaultColor || cell.inverse {
                    let bgCol = cell.inverse
                        ? nsColor(for: cell.fg, isFg: true)
                        : nsColor(for: cell.bg, isFg: false)
                    bgCol.setFill()
                    NSRect(x: x, y: y, width: cellWidth, height: cellHeight).fill()
                }
            }

            // 2. Dessiner les caractères (groupés par même style pour la vitesse)
            var cIdx = 0
            let colCount = rowCells.count
            while cIdx < colCount {
                let cell = rowCells[cIdx]
                if cell.char == " " && !cell.underline {
                    cIdx += 1
                    continue
                }
                let runStart = cIdx
                let fgRaw = cell.inverse ? cell.bg : cell.fg
                let bold = cell.bold
                let underline = cell.underline
                var text = String(cell.char)
                cIdx += 1
                while cIdx < colCount {
                    let next = rowCells[cIdx]
                    let nextFg = next.inverse ? next.bg : next.fg
                    if nextFg == fgRaw && next.bold == bold && next.underline == underline && next.inverse == cell.inverse {
                        text.append(next.char)
                        cIdx += 1
                    } else {
                        break
                    }
                }

                let fgCol = cell.inverse
                    ? nsColor(for: cell.bg, isFg: false)
                    : nsColor(for: cell.fg, isFg: true)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: bold ? boldFont : regularFont,
                    .foregroundColor: fgCol
                ]
                if underline {
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }

                let drawPoint = NSPoint(x: padLeft + CGFloat(runStart) * cellWidth, y: y + 1)
                (text as NSString).draw(at: drawPoint, withAttributes: attrs)
            }
        }

        // 3. Dessiner le curseur si on est en bas (scrollOffset == 0)
        if scrollOffset == 0 && emulator.cursorVisible {
            let cx = padLeft + CGFloat(emulator.cursorCol) * cellWidth
            let cy = padTop + CGFloat(emulator.cursorRow) * cellHeight
            let cursorRect = NSRect(x: cx, y: cy, width: cellWidth, height: cellHeight)
            if isFocused {
                cursorColor.setFill()
                cursorRect.fill()
                // Redessiner le caractère sous le curseur en sombre pour la lisibilité
                if emulator.cursorRow < emulator.grid.count && emulator.cursorCol < emulator.grid[emulator.cursorRow].count {
                    let ch = emulator.grid[emulator.cursorRow][emulator.cursorCol].char
                    if ch != " " {
                        let attrs: [NSAttributedString.Key: Any] = [
                            .font: regularFont,
                            .foregroundColor: defaultBgColor
                        ]
                        (String(ch) as NSString).draw(at: NSPoint(x: cx, y: cy + 1), withAttributes: attrs)
                    }
                }
            } else {
                cursorColor.setStroke()
                let path = NSBezierPath(rect: cursorRect.insetBy(dx: 0.5, dy: 0.5))
                path.stroke()
            }
        }
    }

    // MARK: - Souris & Sélection & Menu Contextuel

    private func cellCoordinates(for event: NSEvent) -> (row: Int, col: Int) {
        let pt = convert(event.locationInWindow, from: nil)
        let col = max(0, Int(floor((pt.x - 6) / cellWidth)))
        let row = max(0, Int(floor((pt.y - 4) / cellHeight)))
        let maxR = max(0, (session?.emulator.rows ?? 1) - 1)
        let maxC = max(0, (session?.emulator.cols ?? 1) - 1)
        return (min(row, maxR), min(col, maxC))
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let coord = cellCoordinates(for: event)
        if event.clickCount == 2, let emulator = session?.emulator {
            let rowsToDraw = displayedRows(emulator: emulator)
            if coord.row < rowsToDraw.count {
                let row = rowsToDraw[coord.row]
                var left = coord.col
                var right = coord.col
                while left > 0 && !row[left - 1].char.isWhitespace { left -= 1 }
                while right + 1 < row.count && !row[right + 1].char.isWhitespace { right += 1 }
                selectionStart = (coord.row, left)
                selectionEnd = (coord.row, right)
                needsDisplay = true
                return
            }
        } else if event.clickCount >= 3, let emulator = session?.emulator {
            selectionStart = (coord.row, 0)
            selectionEnd = (coord.row, max(0, emulator.cols - 1))
            needsDisplay = true
            return
        }
        selectionStart = coord
        selectionEnd = nil
        needsDisplay = true
    }

    public override func mouseDragged(with event: NSEvent) {
        selectionEnd = cellCoordinates(for: event)
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let sbCount = session?.emulator.scrollback.count, sbCount > 0 else { return }
        let delta = Int(round(event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 6.0 : 1.0)))
        if delta != 0 {
            scrollOffset = max(0, min(sbCount, scrollOffset + delta))
            needsDisplay = true
        }
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copier", action: #selector(copySelection), keyEquivalent: "c")
        menu.addItem(withTitle: "Coller", action: #selector(pasteClipboard), keyEquivalent: "v")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Effacer l'écran (clear)", action: #selector(clearTerminal), keyEquivalent: "")
        menu.addItem(withTitle: "Reconnecter la session SSH", action: #selector(reconnectTerminal), keyEquivalent: "")
        return menu
    }

    @objc public func copySelection() {
        guard let emulator = session?.emulator else { return }
        let rowsToDraw = displayedRows(emulator: emulator)
        var text = ""

        if let range = normalizedSelection() {
            for r in range.start.row...min(range.end.row, rowsToDraw.count - 1) {
                let row = rowsToDraw[r]
                let cStart = (r == range.start.row) ? range.start.col : 0
                let cEnd = (r == range.end.row) ? min(range.end.col, row.count - 1) : (row.count - 1)
                if cStart <= cEnd && cStart < row.count {
                    let line = String(row[cStart...cEnd].map { $0.char })
                    text += line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                }
                if r < range.end.row { text += "\n" }
            }
        } else {
            // Si aucune sélection active, copier tout l'écran visible
            text = rowsToDraw.map { row in
                String(row.map { $0.char }).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }

        if !text.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    @objc public func pasteClipboard() {
        guard let str = NSPasteboard.general.string(forType: .string), !str.isEmpty else { return }
        scrollOffset = 0
        let normalized = str.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        session?.sendString(normalized)
    }

    @objc public func clearTerminal() {
        scrollOffset = 0
        session?.sendString("\u{0C}") // Ctrl+L
    }

    @objc public func reconnectTerminal() {
        scrollOffset = 0
        session?.reconnect()
    }

    private func normalizedSelection() -> (start: (row: Int, col: Int), end: (row: Int, col: Int))? {
        guard let s = selectionStart, let e = selectionEnd else { return nil }
        if s.row < e.row || (s.row == e.row && s.col <= e.col) {
            return (s, e)
        }
        return (e, s)
    }

    private func isCellSelected(row: Int, col: Int, range: (start: (row: Int, col: Int), end: (row: Int, col: Int))?) -> Bool {
        guard let r = range else { return false }
        if row < r.start.row || row > r.end.row { return false }
        if row == r.start.row && row == r.end.row {
            return col >= r.start.col && col <= r.end.col
        }
        if row == r.start.row { return col >= r.start.col }
        if row == r.end.row { return col <= r.end.col }
        return true
    }

    // MARK: - Saisie Clavier Complète (AZERTY / QWERTY / Ctrl / Flèches / Fn)

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return false }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "v" {
                pasteClipboard()
                return true
            }
            if key == "c" {
                copySelection()
                return true
            }
            if key == "+" || key == "=" {
                fontSize += 1
                return true
            }
            if key == "-" {
                fontSize -= 1
                return true
            }
            if key == "0" {
                fontSize = 13
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        guard let session = session else { return }

        // Effacer la sélection et revenir en bas dès qu'on tape
        if scrollOffset != 0 {
            scrollOffset = 0
            needsDisplay = true
        }
        if selectionEnd != nil {
            selectionStart = nil
            selectionEnd = nil
            needsDisplay = true
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let appCursor = session.emulator.applicationCursorKeys

        // Raccourcis Command (Cmd+V, Cmd+C)
        if mods.contains(.command) {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "v" { pasteClipboard(); return }
            if key == "c" { copySelection(); return }
            super.keyDown(with: event)
            return
        }

        // Combinaisons Control (Ctrl+C, Ctrl+D, Ctrl+O, Ctrl+X, Ctrl+L, etc.)
        if mods.contains(.control), let raw = event.charactersIgnoringModifiers?.lowercased(), let first = raw.unicodeScalars.first {
            let val = first.value
            if val >= 97 && val <= 122 { // a..z -> 1..26
                let ctrlByte = UInt8(val - 96)
                session.sendBytes(Data([ctrlByte]))
                return
            }
            switch raw {
            case "[", "3": session.sendBytes(Data([0x1B])); return
            case "\\", "4": session.sendBytes(Data([0x1C])); return
            case "]", "5": session.sendBytes(Data([0x1D])); return
            case "^", "6": session.sendBytes(Data([0x1E])); return
            case "_", "7": session.sendBytes(Data([0x1F])); return
            case " ", "2": session.sendBytes(Data([0x00])); return
            default: break
            }
        }

        // Touches spéciales par keyCode
        switch event.keyCode {
        case 36, 76: // Return / Enter
            session.sendString("\r")
            return
        case 51: // Backspace
            session.sendBytes(Data([0x7F]))
            return
        case 117: // Forward Delete
            session.sendString("\u{1B}[3~")
            return
        case 48: // Tab / Shift+Tab
            session.sendString(mods.contains(.shift) ? "\u{1B}[Z" : "\t")
            return
        case 53: // Escape
            session.sendBytes(Data([0x1B]))
            return
        case 126: // Up
            session.sendString(appCursor ? "\u{1B}OA" : "\u{1B}[A")
            return
        case 125: // Down
            session.sendString(appCursor ? "\u{1B}OB" : "\u{1B}[B")
            return
        case 123: // Left
            session.sendString(appCursor ? "\u{1B}OD" : "\u{1B}[D")
            return
        case 124: // Right
            session.sendString(appCursor ? "\u{1B}OC" : "\u{1B}[C")
            return
        case 115: // Home
            session.sendString("\u{1B}[H")
            return
        case 119: // End
            session.sendString("\u{1B}[F")
            return
        case 116: // Page Up
            session.sendString("\u{1B}[5~")
            return
        case 121: // Page Down
            session.sendString("\u{1B}[6~")
            return
        case 122: session.sendString("\u{1B}OP"); return // F1
        case 120: session.sendString("\u{1B}OQ"); return // F2
        case 99:  session.sendString("\u{1B}OR"); return // F3
        case 118: session.sendString("\u{1B}OS"); return // F4
        case 96:  session.sendString("\u{1B}[15~"); return // F5
        case 97:  session.sendString("\u{1B}[17~"); return // F6
        case 98:  session.sendString("\u{1B}[18~"); return // F7
        case 100: session.sendString("\u{1B}[19~"); return // F8
        case 101: session.sendString("\u{1B}[20~"); return // F9
        case 109: session.sendString("\u{1B}[21~"); return // F10
        case 103: session.sendString("\u{1B}[23~"); return // F11
        case 111: session.sendString("\u{1B}[24~"); return // F12
        default:
            break
        }

        // Caractères normaux (gère parfaitement le clavier français AZERTY + Option : |, ~, {, }, [, ], \, @, #...)
        if let chars = event.characters, !chars.isEmpty {
            session.sendString(chars)
        }
    }
}

public struct TerminalCanvasRepresentable: NSViewRepresentable {
    @ObservedObject var session: SSHTerminalSession
    var fontSize: CGFloat
    var theme: TerminalTheme
    var searchQuery: String

    public init(
        session: SSHTerminalSession,
        fontSize: CGFloat = 13,
        theme: TerminalTheme = .obsidian,
        searchQuery: String = ""
    ) {
        self.session = session
        self.fontSize = fontSize
        self.theme = theme
        self.searchQuery = searchQuery
    }

    public func makeNSView(context: Context) -> TerminalCanvasView {
        let view = TerminalCanvasView(frame: .zero)
        view.fontSize = fontSize
        view.theme = theme
        view.searchQuery = searchQuery
        view.session = session
        return view
    }

    public func updateNSView(_ nsView: TerminalCanvasView, context: Context) {
        if nsView.fontSize != fontSize {
            nsView.fontSize = fontSize
        }
        if nsView.theme != theme {
            nsView.theme = theme
        }
        if nsView.searchQuery != searchQuery {
            nsView.searchQuery = searchQuery
        }
        if nsView.session !== session {
            nsView.session = session
        }
        nsView.needsDisplay = true
    }

    @available(macOS 13.0, *)
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: TerminalCanvasView, context: Context) -> CGSize? {
        CGSize(
            width: max(200, proposal.width ?? 700),
            height: max(100, proposal.height ?? 300)
        )
    }
}

/// Vue complète du vrai terminal SSH interactif avec barre d'outils façon Bitvise
public struct SSHTerminalView: View {
    @ObservedObject var session: SSHTerminalSession
    let showHeader: Bool
    var fontSize: CGFloat
    var theme: TerminalTheme
    var searchQuery: String

    public init(
        session: SSHTerminalSession,
        showHeader: Bool = true,
        fontSize: CGFloat = 13,
        theme: TerminalTheme = .obsidian,
        searchQuery: String = ""
    ) {
        self.session = session
        self.showHeader = showHeader
        self.fontSize = fontSize
        self.theme = theme
        self.searchQuery = searchQuery
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showHeader {
                HStack(spacing: 10) {
                    Circle()
                        .fill(session.isRunning ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Label("Terminal SSH Interactif", systemImage: "terminal.fill")
                        .font(.headline)
                    Text(session.statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Spacer()

                    Button(action: {
                        if let str = NSPasteboard.general.string(forType: .string) {
                            let norm = str.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
                            session.sendString(norm)
                        }
                    }) {
                        Label("Coller", systemImage: "doc.on.clipboard")
                    }
                    .controlSize(.small)

                    Button(action: { session.sendString("\u{0C}") }) {
                        Label("Effacer", systemImage: "trash")
                    }
                    .controlSize(.small)

                    Button(action: { session.reconnect() }) {
                        Label("Reconnecter", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)

                    Button(action: { session.openExternalTerminal() }) {
                        Label("Terminal.app", systemImage: "macwindow.badge.plus")
                    }
                    .controlSize(.small)
                    .help("Ouvrir dans une fenêtre Terminal macOS dédiée")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor))
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(2)

                Divider()
            }

            TerminalCanvasRepresentable(session: session, fontSize: fontSize, theme: theme, searchQuery: searchQuery)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}
