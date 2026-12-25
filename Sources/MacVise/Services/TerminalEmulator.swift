import AppKit
import Foundation
import SwiftUI

public enum TerminalTheme: String, CaseIterable, Codable, Sendable {
    case obsidian = "Obsidian"
    case matrix = "Matrix"
    case macviseClassic = "MacVise Classic"
    case solarizedDark = "Solarized Dark"
    // Thèmes secrets (Easter Egg #2 : 5 clics sur le numéro de version dans les Réglages)
    case cyberpunkNeon = "Cyberpunk Neon"
    case retroCRT = "Retro CRT 1984"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "Bitvise Classic" {
            self = .macviseClassic
        } else {
            self = TerminalTheme(rawValue: raw) ?? .obsidian
        }
    }

    public var isSecret: Bool {
        self == .cyberpunkNeon || self == .retroCRT
    }

    /// Thèmes affichés dans les sélecteurs (les thèmes secrets n'apparaissent qu'une fois débloqués)
    public static func available(secretUnlocked: Bool) -> [TerminalTheme] {
        allCases.filter { secretUnlocked || !$0.isSecret }
    }

    public var bgColor: NSColor {
        switch self {
        case .obsidian: return NSColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        case .matrix: return NSColor(red: 0.02, green: 0.05, blue: 0.02, alpha: 1.0)
        case .macviseClassic: return NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        case .solarizedDark: return NSColor(red: 0.0, green: 0.168, blue: 0.211, alpha: 1.0)
        case .cyberpunkNeon: return NSColor(red: 0.08, green: 0.02, blue: 0.14, alpha: 1.0)
        case .retroCRT: return NSColor(red: 0.06, green: 0.04, blue: 0.0, alpha: 1.0)
        }
    }

    public var fgColor: NSColor {
        switch self {
        case .obsidian: return NSColor(red: 0.90, green: 0.93, blue: 0.96, alpha: 1.0)
        case .matrix: return NSColor(red: 0.20, green: 0.95, blue: 0.35, alpha: 1.0)
        case .macviseClassic: return NSColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1.0)
        case .solarizedDark: return NSColor(red: 0.514, green: 0.580, blue: 0.588, alpha: 1.0)
        case .cyberpunkNeon: return NSColor(red: 1.0, green: 0.25, blue: 0.85, alpha: 1.0)
        case .retroCRT: return NSColor(red: 1.0, green: 0.72, blue: 0.0, alpha: 1.0)
        }
    }

    public var cursorColor: NSColor {
        switch self {
        case .obsidian: return NSColor(red: 0.35, green: 0.85, blue: 0.55, alpha: 0.85)
        case .matrix: return NSColor(red: 0.10, green: 1.0, blue: 0.30, alpha: 0.9)
        case .macviseClassic: return NSColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 0.85)
        case .solarizedDark: return NSColor(red: 0.165, green: 0.631, blue: 0.596, alpha: 0.85)
        case .cyberpunkNeon: return NSColor(red: 0.0, green: 0.95, blue: 1.0, alpha: 0.9)
        case .retroCRT: return NSColor(red: 1.0, green: 0.85, blue: 0.3, alpha: 0.9)
        }
    }

    /// Couleur d'accentuation appliquée à toute l'interface MacVise (boutons, onglets actifs, sélections)
    public var accentSwiftUIColor: Color {
        switch self {
        case .obsidian: return Color(red: 0.28, green: 0.78, blue: 0.56)
        case .matrix: return Color(red: 0.14, green: 0.90, blue: 0.32)
        case .macviseClassic: return Color(red: 0.25, green: 0.58, blue: 0.95)
        case .solarizedDark: return Color(red: 0.165, green: 0.631, blue: 0.596)
        case .cyberpunkNeon: return Color(red: 1.0, green: 0.22, blue: 0.82)
        case .retroCRT: return Color(red: 1.0, green: 0.70, blue: 0.05)
        }
    }

    /// Teinte de fond de la fenêtre en mode sombre / clair
    public func appBackgroundTint(isLight: Bool) -> Color {
        if isLight {
            return accentSwiftUIColor.opacity(0.06)
        }
        return Color(nsColor: bgColor).opacity(0.88)
    }

    /// Teinte subtile des barres d'outils et panneaux latéraux
    public func chromeTint(isLight: Bool) -> Color {
        if isLight {
            return accentSwiftUIColor.opacity(0.10)
        }
        return Color(nsColor: bgColor).opacity(0.95)
    }
}

public struct TerminalCell: Sendable {
    public var char: Character
    public var fg: UInt32   // 0xRRGGBB, 0xFF000000 = default fg
    public var bg: UInt32   // 0xRRGGBB, 0xFF000000 = default bg
    public var bold: Bool
    public var underline: Bool
    public var inverse: Bool

    public static let defaultColor: UInt32 = 0xFF000000

    public static let blank = TerminalCell(
        char: " ",
        fg: defaultColor,
        bg: defaultColor,
        bold: false,
        underline: false,
        inverse: false
    )
}

/// Émulateur VT100 / xterm-256color natif avec scrollback, régions de défilement et écran alternatif (nano, htop, vim)
public final class TerminalEmulator {
    public private(set) var rows: Int
    public private(set) var cols: Int

    public private(set) var grid: [[TerminalCell]]
    public private(set) var scrollback: [[TerminalCell]] = []
    public let maxScrollback = 3000

    public private(set) var cursorRow: Int = 0
    public private(set) var cursorCol: Int = 0
    public private(set) var cursorVisible: Bool = true
    public private(set) var applicationCursorKeys: Bool = false
    public private(set) var windowTitle: String = ""

    // Attributs SGR courants
    private var curFg: UInt32 = TerminalCell.defaultColor
    private var curBg: UInt32 = TerminalCell.defaultColor
    private var curBold: Bool = false
    private var curUnderline: Bool = false
    private var curInverse: Bool = false

    // Région de scroll (0-indexed, inclusif)
    private var scrollTop: Int = 0
    private var scrollBottom: Int

    // État sauvegardé (DECSC / DECRC)
    private var savedRow: Int = 0
    private var savedCol: Int = 0
    private var savedFg: UInt32 = TerminalCell.defaultColor
    private var savedBg: UInt32 = TerminalCell.defaultColor
    private var savedBold: Bool = false
    private var savedUnderline: Bool = false
    private var savedInverse: Bool = false

    // Écran alternatif (pour nano, vim, htop, less)
    private var isUsingAltScreen: Bool = false
    private var mainGridBackup: [[TerminalCell]]?
    private var mainCursorRowBackup: Int = 0
    private var mainCursorColBackup: Int = 0

    // Machine à états du parseur VT100
    private enum ParseState {
        case normal
        case escape
        case csi
        case osc
        case oscEscape
        case charset // ESC ( X, ESC ) X
    }
    private var state: ParseState = .normal
    private var csiBuffer: String = ""
    private var oscBuffer: String = ""
    private var utf8Pending: [UInt8] = []
    private var pendingWrap: Bool = false

    public var onUpdate: (() -> Void)?

    public init(rows: Int = 24, cols: Int = 80) {
        self.rows = max(4, rows)
        self.cols = max(10, cols)
        self.scrollBottom = self.rows - 1
        self.grid = Self.makeBlankGrid(rows: self.rows, cols: self.cols)
    }

    private static func makeBlankRow(cols: Int) -> [TerminalCell] {
        Array(repeating: TerminalCell.blank, count: cols)
    }

    private static func makeBlankGrid(rows: Int, cols: Int) -> [[TerminalCell]] {
        (0..<rows).map { _ in makeBlankRow(cols: cols) }
    }

    public func resize(rows newRows: Int, cols newCols: Int) {
        let r = max(4, newRows)
        let c = max(10, newCols)
        guard r != rows || c != cols else { return }

        var newGrid = Self.makeBlankGrid(rows: r, cols: c)
        let copyRows = min(rows, r)
        for row in 0..<copyRows {
            let copyCols = min(cols, c)
            for col in 0..<copyCols {
                newGrid[row][col] = grid[row][col]
            }
        }

        self.rows = r
        self.cols = c
        self.grid = newGrid
        self.scrollTop = 0
        self.scrollBottom = r - 1
        self.cursorRow = min(cursorRow, r - 1)
        self.cursorCol = min(cursorCol, c - 1)
        self.pendingWrap = false
        onUpdate?()
    }

    public func reset() {
        isUsingAltScreen = false
        mainGridBackup = nil
        scrollback.removeAll()
        grid = Self.makeBlankGrid(rows: rows, cols: cols)
        cursorRow = 0
        cursorCol = 0
        scrollTop = 0
        scrollBottom = rows - 1
        resetAttributes()
        pendingWrap = false
        state = .normal
        csiBuffer = ""
        oscBuffer = ""
        utf8Pending.removeAll()
        onUpdate?()
    }

    private func resetAttributes() {
        curFg = TerminalCell.defaultColor
        curBg = TerminalCell.defaultColor
        curBold = false
        curUnderline = false
        curInverse = false
    }

    public func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        var bytes = utf8Pending
        bytes.append(contentsOf: data)
        utf8Pending.removeAll()

        var i = 0
        let count = bytes.count
        while i < count {
            let b = bytes[i]
            if b < 0x80 {
                processCharacter(Character(UnicodeScalar(b)))
                i += 1
            } else {
                // Décodage UTF-8 multi-octets
                let seqLen: Int
                if (b & 0xE0) == 0xC0 { seqLen = 2 }
                else if (b & 0xF0) == 0xE0 { seqLen = 3 }
                else if (b & 0xF8) == 0xF0 { seqLen = 4 }
                else {
                    i += 1
                    continue
                }

                if i + seqLen > count {
                    utf8Pending = Array(bytes[i..<count])
                    break
                }

                let slice = bytes[i..<(i + seqLen)]
                if let str = String(bytes: slice, encoding: .utf8) {
                    for ch in str {
                        processCharacter(ch)
                    }
                }
                i += seqLen
            }
        }
        onUpdate?()
    }

    private func processCharacter(_ ch: Character) {
        switch state {
        case .normal:
            handleNormal(ch)
        case .escape:
            handleEscape(ch)
        case .csi:
            handleCSI(ch)
        case .osc:
            handleOSC(ch)
        case .oscEscape:
            if ch == "\\" {
                finishOSC()
                state = .normal
            } else {
                state = .osc
            }
        case .charset:
            state = .normal
        }
    }

    private func handleNormal(_ ch: Character) {
        guard let scalar = ch.unicodeScalars.first else { return }
        let v = scalar.value

        switch v {
        case 0x1B: // ESC
            state = .escape
        case 0x07: // BEL
            break
        case 0x08: // BS
            pendingWrap = false
            if cursorCol > 0 { cursorCol -= 1 }
        case 0x09: // TAB
            pendingWrap = false
            let nextTab = ((cursorCol / 8) + 1) * 8
            cursorCol = min(cols - 1, nextTab)
        case 0x0A, 0x0B, 0x0C: // LF, VT, FF
            pendingWrap = false
            lineFeed()
        case 0x0D: // CR
            pendingWrap = false
            cursorCol = 0
        case 0x00...0x1F, 0x7F:
            break
        default:
            putChar(ch)
        }
    }

    private func putChar(_ ch: Character) {
        if pendingWrap {
            cursorCol = 0
            lineFeed()
            pendingWrap = false
        }

        if cursorRow >= 0 && cursorRow < rows && cursorCol >= 0 && cursorCol < cols {
            grid[cursorRow][cursorCol] = TerminalCell(
                char: ch,
                fg: curFg,
                bg: curBg,
                bold: curBold,
                underline: curUnderline,
                inverse: curInverse
            )
        }

        if cursorCol + 1 >= cols {
            pendingWrap = true
        } else {
            cursorCol += 1
        }
    }

    private func lineFeed() {
        if cursorRow == scrollBottom {
            scrollUp(lines: 1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    private func reverseIndex() {
        if cursorRow == scrollTop {
            scrollDown(lines: 1)
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    private func scrollUp(lines: Int) {
        let n = max(1, min(lines, scrollBottom - scrollTop + 1))
        for _ in 0..<n {
            let removed = grid.remove(at: scrollTop)
            if !isUsingAltScreen && scrollTop == 0 && scrollBottom == rows - 1 {
                scrollback.append(removed)
                if scrollback.count > maxScrollback {
                    scrollback.removeFirst(scrollback.count - maxScrollback)
                }
            }
            grid.insert(Self.makeBlankRow(cols: cols), at: scrollBottom)
        }
    }

    private func scrollDown(lines: Int) {
        let n = max(1, min(lines, scrollBottom - scrollTop + 1))
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(Self.makeBlankRow(cols: cols), at: scrollTop)
        }
    }

    private func handleEscape(_ ch: Character) {
        switch ch {
        case "[":
            state = .csi
            csiBuffer = ""
        case "]":
            state = .osc
            oscBuffer = ""
        case "(", ")", "*", "+":
            state = .charset
        case "7": // DECSC
            saveCursor()
            state = .normal
        case "8": // DECRC
            restoreCursor()
            state = .normal
        case "D": // IND
            pendingWrap = false
            lineFeed()
            state = .normal
        case "E": // NEL
            pendingWrap = false
            cursorCol = 0
            lineFeed()
            state = .normal
        case "M": // RI
            pendingWrap = false
            reverseIndex()
            state = .normal
        case "c": // RIS
            reset()
        case "=", ">": // DECKPAM / DECKPNM
            state = .normal
        default:
            state = .normal
        }
    }

    private func handleOSC(_ ch: Character) {
        if ch == "\u{07}" {
            finishOSC()
            state = .normal
        } else if ch == "\u{1B}" {
            state = .oscEscape
        } else {
            oscBuffer.append(ch)
            if oscBuffer.count > 1024 {
                state = .normal
            }
        }
    }

    private func finishOSC() {
        // OSC 0;title ou OSC 2;title
        if let semi = oscBuffer.firstIndex(of: ";") {
            let code = oscBuffer[..<semi]
            if code == "0" || code == "2" {
                windowTitle = String(oscBuffer[oscBuffer.index(after: semi)...])
            }
        }
        oscBuffer = ""
    }

    private func handleCSI(_ ch: Character) {
        guard let scalar = ch.unicodeScalars.first else {
            state = .normal
            return
        }
        let v = scalar.value
        if v >= 0x40 && v <= 0x7E {
            executeCSI(finalChar: ch, paramsString: csiBuffer)
            state = .normal
            csiBuffer = ""
        } else {
            csiBuffer.append(ch)
            if csiBuffer.count > 128 {
                state = .normal
                csiBuffer = ""
            }
        }
    }

    private func executeCSI(finalChar: Character, paramsString: String) {
        let isPrivate = paramsString.hasPrefix("?")
        let cleanParams = isPrivate ? String(paramsString.dropFirst()) : paramsString
        // Retirer d'éventuels préfixes intermédiaires (>, !, espace)
        let numericOnly = cleanParams.filter { $0.isNumber || $0 == ";" }
        let params: [Int] = numericOnly.isEmpty
            ? []
            : numericOnly.split(separator: ";", omittingEmptySubsequences: false).map { min(65535, max(0, Int($0) ?? 0)) }

        func p(_ idx: Int, default def: Int) -> Int {
            guard idx < params.count, params[idx] != 0 else { return def }
            return params[idx]
        }

        if isPrivate {
            switch finalChar {
            case "h":
                for mode in params { setPrivateMode(mode, enabled: true) }
            case "l":
                for mode in params { setPrivateMode(mode, enabled: false) }
            default:
                break
            }
            return
        }

        switch finalChar {
        case "A": // CUU
            pendingWrap = false
            cursorRow = max(scrollTop, cursorRow - p(0, default: 1))
        case "B", "e": // CUD
            pendingWrap = false
            cursorRow = min(scrollBottom, cursorRow + p(0, default: 1))
        case "C", "a": // CUF
            pendingWrap = false
            cursorCol = min(cols - 1, cursorCol + p(0, default: 1))
        case "D": // CUB
            pendingWrap = false
            cursorCol = max(0, cursorCol - p(0, default: 1))
        case "E": // CNL
            pendingWrap = false
            cursorCol = 0
            cursorRow = min(scrollBottom, cursorRow + p(0, default: 1))
        case "F": // CPL
            pendingWrap = false
            cursorCol = 0
            cursorRow = max(scrollTop, cursorRow - p(0, default: 1))
        case "G", "`": // CHA
            pendingWrap = false
            cursorCol = max(0, min(cols - 1, p(0, default: 1) - 1))
        case "H", "f": // CUP
            pendingWrap = false
            let r = p(0, default: 1) - 1
            let c = p(1, default: 1) - 1
            cursorRow = max(0, min(rows - 1, r))
            cursorCol = max(0, min(cols - 1, c))
        case "d": // VPA
            pendingWrap = false
            cursorRow = max(0, min(rows - 1, p(0, default: 1) - 1))
        case "J": // ED
            eraseInDisplay(mode: params.first ?? 0)
        case "K": // EL
            eraseInLine(mode: params.first ?? 0)
        case "L": // IL (Insert Lines)
            insertLines(p(0, default: 1))
        case "M": // DL (Delete Lines)
            deleteLines(p(0, default: 1))
        case "@": // ICH (Insert Characters)
            insertChars(p(0, default: 1))
        case "P": // DCH (Delete Characters)
            deleteChars(p(0, default: 1))
        case "X": // ECH (Erase Characters)
            eraseChars(p(0, default: 1))
        case "S": // SU
            scrollUp(lines: p(0, default: 1))
        case "T": // SD
            scrollDown(lines: p(0, default: 1))
        case "r": // DECSTBM (Set Scroll Region)
            let top = max(0, min(rows - 1, p(0, default: 1) - 1))
            let bot = max(top, min(rows - 1, p(1, default: rows) - 1))
            scrollTop = top
            scrollBottom = bot
            cursorRow = 0
            cursorCol = 0
            pendingWrap = false
        case "s":
            saveCursor()
        case "u":
            restoreCursor()
        case "m":
            applySGR(params.isEmpty ? [0] : params)
        default:
            break
        }
    }

    private func setPrivateMode(_ mode: Int, enabled: Bool) {
        switch mode {
        case 1:
            applicationCursorKeys = enabled
        case 25:
            cursorVisible = enabled
        case 47, 1047, 1049:
            if enabled && !isUsingAltScreen {
                mainGridBackup = grid
                mainCursorRowBackup = cursorRow
                mainCursorColBackup = cursorCol
                isUsingAltScreen = true
                grid = Self.makeBlankGrid(rows: rows, cols: cols)
                cursorRow = 0
                cursorCol = 0
                scrollTop = 0
                scrollBottom = rows - 1
                pendingWrap = false
            } else if !enabled && isUsingAltScreen {
                if let backup = mainGridBackup {
                    grid = backup
                    // Ajuster si la taille a changé pendant l'écran alternatif
                    if grid.count != rows || (grid.first?.count ?? 0) != cols {
                        let oldRows = grid.count
                        let oldCols = grid.first?.count ?? 0
                        var resized = Self.makeBlankGrid(rows: rows, cols: cols)
                        for r in 0..<min(oldRows, rows) {
                            for c in 0..<min(oldCols, cols) {
                                resized[r][c] = grid[r][c]
                            }
                        }
                        grid = resized
                    }
                }
                mainGridBackup = nil
                isUsingAltScreen = false
                cursorRow = min(mainCursorRowBackup, rows - 1)
                cursorCol = min(mainCursorColBackup, cols - 1)
                scrollTop = 0
                scrollBottom = rows - 1
                pendingWrap = false
            }
        default:
            break
        }
    }

    private func eraseInDisplay(mode: Int) {
        let blankCell = TerminalCell(char: " ", fg: curFg, bg: curBg, bold: false, underline: false, inverse: false)
        switch mode {
        case 0: // Curseur jusqu'à la fin
            for c in cursorCol..<cols { grid[cursorRow][c] = blankCell }
            if cursorRow + 1 < rows {
                for r in (cursorRow + 1)..<rows {
                    grid[r] = Array(repeating: blankCell, count: cols)
                }
            }
        case 1: // Début jusqu'au curseur
            for r in 0..<cursorRow {
                grid[r] = Array(repeating: blankCell, count: cols)
            }
            for c in 0...min(cursorCol, cols - 1) { grid[cursorRow][c] = blankCell }
        case 2, 3: // Tout l'écran
            for r in 0..<rows {
                grid[r] = Array(repeating: blankCell, count: cols)
            }
            if mode == 3 { scrollback.removeAll() }
        default:
            break
        }
    }

    private func eraseInLine(mode: Int) {
        let blankCell = TerminalCell(char: " ", fg: curFg, bg: curBg, bold: false, underline: false, inverse: false)
        switch mode {
        case 0:
            for c in cursorCol..<cols { grid[cursorRow][c] = blankCell }
        case 1:
            for c in 0...min(cursorCol, cols - 1) { grid[cursorRow][c] = blankCell }
        case 2:
            grid[cursorRow] = Array(repeating: blankCell, count: cols)
        default:
            break
        }
    }

    private func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let n = min(count, scrollBottom - cursorRow + 1)
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(Self.makeBlankRow(cols: cols), at: cursorRow)
        }
    }

    private func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop && cursorRow <= scrollBottom else { return }
        let n = min(count, scrollBottom - cursorRow + 1)
        for _ in 0..<n {
            grid.remove(at: cursorRow)
            grid.insert(Self.makeBlankRow(cols: cols), at: scrollBottom)
        }
    }

    private func insertChars(_ count: Int) {
        let n = min(count, cols - cursorCol)
        for _ in 0..<n {
            grid[cursorRow].removeLast()
            grid[cursorRow].insert(TerminalCell.blank, at: cursorCol)
        }
    }

    private func deleteChars(_ count: Int) {
        let n = min(count, cols - cursorCol)
        for _ in 0..<n {
            grid[cursorRow].remove(at: cursorCol)
            grid[cursorRow].append(TerminalCell.blank)
        }
    }

    private func eraseChars(_ count: Int) {
        let end = min(cols, cursorCol + count)
        for c in cursorCol..<end {
            grid[cursorRow][c] = TerminalCell.blank
        }
    }

    private func saveCursor() {
        savedRow = cursorRow
        savedCol = cursorCol
        savedFg = curFg
        savedBg = curBg
        savedBold = curBold
        savedUnderline = curUnderline
        savedInverse = curInverse
    }

    private func restoreCursor() {
        cursorRow = min(savedRow, rows - 1)
        cursorCol = min(savedCol, cols - 1)
        curFg = savedFg
        curBg = savedBg
        curBold = savedBold
        curUnderline = savedUnderline
        curInverse = savedInverse
        pendingWrap = false
    }

    private func applySGR(_ params: [Int]) {
        var i = 0
        while i < params.count {
            let code = params[i]
            switch code {
            case 0:
                resetAttributes()
            case 1:
                curBold = true
            case 4:
                curUnderline = true
            case 7:
                curInverse = true
            case 22:
                curBold = false
            case 24:
                curUnderline = false
            case 27:
                curInverse = false
            case 30...37:
                curFg = Self.ansi16Palette[code - 30]
            case 38:
                if i + 2 < params.count && params[i + 1] == 5 {
                    curFg = Self.color256(params[i + 2])
                    i += 2
                } else if i + 4 < params.count && params[i + 1] == 2 {
                    let r = UInt32(max(0, min(255, params[i + 2])))
                    let g = UInt32(max(0, min(255, params[i + 3])))
                    let b = UInt32(max(0, min(255, params[i + 4])))
                    curFg = (r << 16) | (g << 8) | b
                    i += 4
                }
            case 39:
                curFg = TerminalCell.defaultColor
            case 40...47:
                curBg = Self.ansi16Palette[code - 40]
            case 48:
                if i + 2 < params.count && params[i + 1] == 5 {
                    curBg = Self.color256(params[i + 2])
                    i += 2
                } else if i + 4 < params.count && params[i + 1] == 2 {
                    let r = UInt32(max(0, min(255, params[i + 2])))
                    let g = UInt32(max(0, min(255, params[i + 3])))
                    let b = UInt32(max(0, min(255, params[i + 4])))
                    curBg = (r << 16) | (g << 8) | b
                    i += 4
                }
            case 49:
                curBg = TerminalCell.defaultColor
            case 90...97:
                curFg = Self.ansi16Palette[8 + (code - 90)]
            case 100...107:
                curBg = Self.ansi16Palette[8 + (code - 100)]
            default:
                break
            }
            i += 1
        }
    }

    public static let ansi16Palette: [UInt32] = [
        0x1E1E1E, // 0 Black
        0xE06C75, // 1 Red
        0x98C379, // 2 Green
        0xE5C07B, // 3 Yellow
        0x61AFEF, // 4 Blue
        0xC678DD, // 5 Magenta
        0x56B6C2, // 6 Cyan
        0xDCDFE4, // 7 White
        0x5C6370, // 8 Bright Black
        0xFF7B86, // 9 Bright Red
        0xB5E890, // 10 Bright Green
        0xFFD68A, // 11 Bright Yellow
        0x79C0FF, // 12 Bright Blue
        0xDF95F5, // 13 Bright Magenta
        0x72D5E0, // 14 Bright Cyan
        0xFFFFFF  // 15 Bright White
    ]

    public static func color256(_ n: Int) -> UInt32 {
        let idx = max(0, min(255, n))
        if idx < 16 { return ansi16Palette[idx] }
        if idx < 232 {
            let v = idx - 16
            let r = v / 36
            let g = (v % 36) / 6
            let b = v % 6
            let levels: [UInt32] = [0x00, 0x5F, 0x87, 0xAF, 0xD7, 0xFF]
            return (levels[r] << 16) | (levels[g] << 8) | levels[b]
        }
        let gray = UInt32(8 + (idx - 232) * 10)
        return (gray << 16) | (gray << 8) | gray
    }

    /// Exporte tout l'historique (scrollback + écran courant) en texte propre (.log/.txt)
    public func exportFullText() -> String {
        let allRows = scrollback + grid
        let lines = allRows.map { row in
            String(row.map { $0.char }).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// Compte le nombre d'occurrences d'une recherche dans tout l'historique + écran
    public func searchMatchCount(query: String) -> Int {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return 0 }
        let full = exportFullText().lowercased()
        let needle = q.lowercased()
        var count = 0
        var searchRange = full.startIndex..<full.endIndex
        while let found = full.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<full.endIndex
        }
        return count
    }
}
