struct Rect: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }

    /// Splits off the first `rows` rows.
    func split(top rows: Int) -> (top: Rect, rest: Rect) {
        let rows = max(0, min(rows, height))
        return (
            Rect(x: x, y: y, width: width, height: rows),
            Rect(x: x, y: y + rows, width: width, height: height - rows)
        )
    }
}

struct Cell: Equatable {
    var character: Character = " "
    /// 0 for the second half of a wide character.
    var width: UInt8 = 1
    var style = TextStyle.plain

    static let blank = Cell()
}

/// One frame, drawn in memory and compared with the last one.
struct Canvas {
    let width: Int
    let height: Int
    private(set) var cells: [Cell]

    init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        cells = Array(repeating: .blank, count: self.width * self.height)
    }

    var bounds: Rect { Rect(x: 0, y: 0, width: width, height: height) }

    func row(_ y: Int) -> ArraySlice<Cell> { cells[(y * width)..<((y + 1) * width)] }

    /// Draws up to `limit` columns, cut with an ellipsis. Returns the column
    /// after the text.
    @discardableResult
    mutating func put(_ text: String, x: Int, y: Int, style: TextStyle = .plain, limit: Int? = nil) -> Int {
        guard y >= 0, y < height, x >= 0, x < width else { return x }
        let room = min(limit ?? .max, width - x)
        var column = x
        for character in TextWidth.truncate(text, to: room) {
            let columns = TextWidth.of(character)
            guard columns > 0 else { continue }
            place(character, columns, x: column, y: y, style: style)
            column += columns
        }
        return column
    }

    @discardableResult
    mutating func put(_ line: StyledLine, x: Int, y: Int, limit: Int? = nil) -> Int {
        let end = x + min(limit ?? .max, max(0, width - x))
        var column = x
        for span in line where column < end {
            let wanted = TextWidth.of(span.text)
            column = put(span.text, x: column, y: y, style: span.style, limit: end - column)
            if wanted > end - column, column >= end { break }
        }
        return column
    }

    mutating func fill(_ rect: Rect, with character: Character = " ", style: TextStyle = .plain) {
        for y in max(0, rect.y)..<max(max(0, rect.y), min(height, rect.maxY)) {
            for x in max(0, rect.x)..<max(max(0, rect.x), min(width, rect.maxX)) {
                place(character, 1, x: x, y: y, style: style)
            }
        }
    }

    private mutating func place(_ character: Character, _ columns: Int, x: Int, y: Int, style: TextStyle) {
        let index = y * width + x
        // Half of a wide character can't stay behind.
        if cells[index].width == 0, x > 0 { cells[index - 1] = .blank }
        let last = index + columns - 1
        if x + columns < width, cells[last].width == 2 || cells[last + 1].width == 0 { cells[last + 1] = .blank }
        cells[index] = Cell(character: character, width: UInt8(columns), style: style)
        if columns == 2, x + 1 < width { cells[index + 1] = Cell(character: " ", width: 0, style: style) }
    }
}
