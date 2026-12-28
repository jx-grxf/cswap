/// The theme's own 16 colors, so text stays readable on light and dark
/// backgrounds. Each one has a meaning: green is active, yellow needs a look,
/// red is full or failed, cyan is a figure. Blue, magenta and the bright ones
/// only tell accounts apart in a chart.
enum Ink: UInt8 {
    case plain = 39
    case red = 31
    case green = 32
    case yellow = 33
    case blue = 34
    case magenta = 35
    case cyan = 36
    case brightGreen = 92
    case brightBlue = 94
    case brightMagenta = 95
}

struct TextStyle: Equatable {
    var ink = Ink.plain
    var bold = false
    var dim = false
    var reverse = false

    static let plain = TextStyle()
    static let bold = TextStyle(bold: true)
    static let dim = TextStyle(dim: true)
    static let reverse = TextStyle(reverse: true)
    static let figure = TextStyle(ink: .cyan)
    static let active = TextStyle(ink: .green)
    static let attention = TextStyle(ink: .yellow)
    static let failure = TextStyle(ink: .red)

    func escape(color: Bool) -> String {
        var codes = "0"
        if bold { codes += ";1" }
        if dim { codes += ";2" }
        if reverse { codes += ";7" }
        if color, ink != .plain { codes += ";\(ink.rawValue)" }
        return "\u{1B}[\(codes)m"
    }
}

struct Span: Equatable {
    var text: String
    var style: TextStyle

    init(_ text: String, _ style: TextStyle = .plain) {
        self.text = text
        self.style = style
    }
}

typealias StyledLine = [Span]

extension Array where Element == Span {
    var width: Int { reduce(0) { $0 + TextWidth.of($1.text) } }

    func padded(to width: Int, right: Bool = false) -> StyledLine {
        let gap = Span(String(repeating: " ", count: Swift.max(0, width - self.width)))
        guard !gap.text.isEmpty else { return self }
        return right ? [gap] + self : self + [gap]
    }

    /// For output that isn't drawn on a canvas.
    func text(styled: Bool, color: Bool) -> String {
        map { span in
            guard styled, span.style != .plain else { return span.text }
            return span.style.escape(color: color) + span.text + "\u{1B}[0m"
        }.joined()
    }
}

/// Breaks at spaces; a word longer than the width is cut.
func wrapped(_ text: String, width: Int) -> [String] {
    var lines: [String] = []
    var line = ""
    for word in text.split(separator: " ").map(String.init) {
        let joined = line.isEmpty ? word : line + " " + word
        if TextWidth.of(joined) <= width {
            line = joined
        } else {
            if !line.isEmpty { lines.append(line) }
            line = TextWidth.truncate(word, to: width)
        }
    }
    if !line.isEmpty { lines.append(line) }
    return lines
}
