import Foundation

/// Edits single members of a JSON file as text, so everything else in it
/// keeps its order, spacing and number format. For files that belong to the
/// user, such as Claude Code's `settings.json`.
struct JSONText {
    struct Malformed: Error {}

    struct Member {
        var key: String
        /// From the first quote of the key to the end of the value.
        var range: Range<Int>
        var value: Range<Int>
    }

    private(set) var bytes: [UInt8]

    init(_ data: Data) throws {
        // Foundation checks the grammar once; the scanner below relies on it.
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { throw Malformed() }
        bytes = [UInt8](data)
    }

    var data: Data { Data(bytes) }

    var root: Range<Int> {
        get throws {
            let start = bytes.firstIndex(of: UInt8(ascii: "{")) ?? 0
            return start..<(try end(ofValueAt: start))
        }
    }

    /// Value of the last member named `key`, which is the one that counts.
    func value(of key: String, in object: Range<Int>) throws -> Range<Int>? {
        try members(of: object).last { $0.key == key }?.value
    }

    func parsed(_ range: Range<Int>) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed)
    }

    // MARK: - Editing

    /// Adds `"key": value` behind the last member. `value` is JSON text.
    mutating func insert(key: String, value: String, into object: Range<Int>) throws {
        try insert("\"\(key)\": \(value)", behind: try members(of: object).last?.range, in: object)
    }

    /// Adds an element behind the last one. `value` is JSON text.
    mutating func append(_ value: String, to array: Range<Int>) throws {
        try insert(value, behind: try elements(of: array).last, in: array)
    }

    private mutating func insert(_ text: String, behind last: Range<Int>?, in container: Range<Int>) throws {
        guard let unit = try indentUnit() else {
            let compact = try Self.compact(text)
            let position = last?.upperBound ?? container.lowerBound + 1
            bytes.insert(contentsOf: Array(((last == nil ? "" : ",") + compact).utf8), at: position)
            return
        }
        let outer = indentation(ofLineAt: container.lowerBound)
        let inner = outer + unit
        let lines = text.components(separatedBy: "\n").map { line -> String in
            let depth = line.prefix { $0 == "\t" }.count
            return String(repeating: unit, count: depth) + line.dropFirst(depth)
        }
        let shown = lines.joined(separator: "\n" + inner)
        if let last {
            bytes.insert(contentsOf: Array((",\n" + inner + shown).utf8), at: last.upperBound)
        } else {
            bytes.replaceSubrange(
                container.lowerBound + 1..<container.upperBound - 1, with: Array(("\n" + inner + shown + "\n" + outer).utf8)
            )
        }
    }

    /// Removes one of `siblings` with its comma. The last one leaves the
    /// container empty.
    mutating func remove(at index: Int, of siblings: [Range<Int>], in container: Range<Int>) {
        let range: Range<Int>
        if siblings.count == 1 {
            range = container.lowerBound + 1..<container.upperBound - 1
        } else if index > 0 {
            range = siblings[index - 1].upperBound..<siblings[index].upperBound
        } else {
            range = siblings[0].lowerBound..<siblings[1].lowerBound
        }
        bytes.removeSubrange(range)
    }

    // MARK: - Scanning

    func members(of object: Range<Int>) throws -> [Member] {
        var result: [Member] = []
        var index = skipSpace(from: object.lowerBound + 1)
        while index < object.upperBound - 1 {
            let keyEnd = try end(ofValueAt: index)
            guard let key = try parsed(index..<keyEnd) as? String else { throw Malformed() }
            let start = skipSpace(from: skipSpace(from: keyEnd) + 1)
            let end = try end(ofValueAt: start)
            result.append(Member(key: key, range: index..<end, value: start..<end))
            index = nextItem(after: end)
        }
        return result
    }

    func elements(of array: Range<Int>) throws -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = skipSpace(from: array.lowerBound + 1)
        while index < array.upperBound - 1 {
            let end = try end(ofValueAt: index)
            result.append(index..<end)
            index = nextItem(after: end)
        }
        return result
    }

    private func nextItem(after end: Int) -> Int {
        let index = skipSpace(from: end)
        return index < bytes.count && bytes[index] == UInt8(ascii: ",") ? skipSpace(from: index + 1) : index
    }

    private func skipSpace(from start: Int) -> Int {
        var index = start
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        return index
    }

    private func end(ofValueAt start: Int) throws -> Int {
        var index = start
        var depth = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                index += 1
                while index < bytes.count, bytes[index] != UInt8(ascii: "\"") {
                    index += bytes[index] == UInt8(ascii: "\\") ? 2 : 1
                }
                index += 1
                if depth == 0 { return index }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                index += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                // Closes the container of a bare number, true, false or null.
                if depth == 0 { return index }
                depth -= 1
                index += 1
                if depth == 0 { return index }
            case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D:
                if depth == 0 { return index }
                index += 1
            default:
                index += 1
            }
        }
        guard depth == 0 else { throw Malformed() }
        return index
    }

    /// Indentation of the first member, nil when the file is on one line.
    private func indentUnit() throws -> String? {
        let object = try root
        guard let first = try members(of: object).first else { return "  " }
        let space = String(decoding: bytes[object.lowerBound + 1..<first.range.lowerBound], as: UTF8.self)
        guard let newline = space.lastIndex(of: "\n") else { return nil }
        let unit = String(space[space.index(after: newline)...])
        return unit.isEmpty ? "  " : unit
    }

    private func indentation(ofLineAt position: Int) -> String {
        let start = bytes[..<position].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        return String(decoding: bytes[start...].prefix { $0 == 0x20 || $0 == 0x09 }, as: UTF8.self)
    }

    private static func compact(_ text: String) throws -> String {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined()
    }
}
