/// Turns a canvas into the escape sequences that change only what differs from
/// the frame before.
struct FrameRenderer {
    var color = true
    var unicode = true
    private var previous: Canvas?

    init(color: Bool = true, unicode: Bool = true) {
        self.color = color
        self.unicode = unicode
    }

    /// The next frame is drawn in full, after a resize or a pause.
    mutating func invalidate() { previous = nil }

    mutating func render(_ canvas: Canvas) -> String {
        defer { previous = canvas }
        var output = ""
        var old = previous
        if old?.width != canvas.width || old?.height != canvas.height {
            old = nil
            output += "\u{1B}[0m\u{1B}[2J"
        }
        var style: TextStyle?
        for y in 0..<canvas.height {
            let row = canvas.row(y)
            let before = old?.row(y)
            if let before, before == row { continue }
            // Terminals disagree on the width of some emoji, so such a row is
            // written again as a whole.
            let whole = before == nil || !row.allSatisfy(isSimple) || !(before!.allSatisfy(isSimple))
            if whole, old != nil {
                output += "\u{1B}[\(y + 1);1H\u{1B}[0m\u{1B}[2K"
                style = .plain
            }
            var cursor = -1
            for x in 0..<canvas.width {
                let cell = row[row.startIndex + x]
                guard cell.width > 0 else { continue }
                if whole {
                    if cell == .blank { continue }
                } else if before![before!.startIndex + x] == cell {
                    continue
                }
                if cursor != x { output += "\u{1B}[\(y + 1);\(x + 1)H" }
                if style != cell.style {
                    output += cell.style.escape(color: color)
                    style = cell.style
                }
                output += unicode ? String(cell.character) : ASCIIFallback.replace(cell.character, columns: Int(cell.width))
                cursor = isSimple(cell) ? x + 1 : -1
            }
        }
        guard !output.isEmpty else { return "" }
        // Terminals that know synchronized output show the frame at once.
        return "\u{1B}[?2026h" + output + "\u{1B}[0m\u{1B}[?2026l"
    }

    private func isSimple(_ cell: Cell) -> Bool {
        cell.width == 1 && cell.character.unicodeScalars.count == 1
    }
}

/// One ASCII character for each symbol cswap draws, same width.
enum ASCIIFallback {
    static func replace(_ character: Character, columns: Int = 1) -> String {
        if character.isASCII { return String(character) }
        let replacement: Character
        switch character {
        case "━", "█": replacement = "#"
        case "▓": replacement = "*"
        case "─", "–", "—": replacement = "-"
        case "▒": replacement = "+"
        case "░": replacement = ":"
        case "·", "…": replacement = "."
        case "│": replacement = "|"
        case "┌", "┐", "└", "┘", "├", "┤": replacement = "+"
        case "●", "▶": replacement = "*"
        case "○": replacement = "o"
        case "✓": replacement = "+"
        case "✗": replacement = "x"
        case "›", "→": replacement = ">"
        case "‹", "←": replacement = "<"
        case "↑": replacement = "^"
        case "↓": replacement = "v"
        case "≈": replacement = "~"
        case "“", "”": replacement = "\""
        case "‘", "’": replacement = "'"
        case "▁", "▂", "▃": replacement = "."
        case "▄", "▅": replacement = ":"
        case "▆", "▇": replacement = "|"
        default: replacement = "?"
        }
        return String(repeating: replacement, count: max(1, columns))
    }

    static func replace(_ text: String) -> String {
        text.allSatisfy(\.isASCII) ? text : text.map { replace($0, columns: max(1, TextWidth.of($0))) }.joined()
    }
}
