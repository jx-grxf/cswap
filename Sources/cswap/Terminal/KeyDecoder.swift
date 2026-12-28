enum Key: Equatable {
    case character(Character)
    case control(Character)
    /// Escape followed by a key in the same burst: Option or Alt.
    case alt(Character)
    case up, down, left, right
    case home, end, pageUp, pageDown
    case enter, tab, backTab, backspace, delete, escape
    /// Bracketed paste. Never treated as keys, so pasted text can't trigger
    /// an action.
    case paste(String)
}

/// Turns terminal input into keys. Input arrives in arbitrary pieces, so an
/// unfinished escape sequence or UTF-8 character waits for the next one.
struct KeyDecoder {
    private var buffer: [UInt8] = []
    private var pasted: [UInt8]?
    private static let pasteEnd: [UInt8] = Array("\u{1B}[201~".utf8)
    private static let pasteLimit = 64 * 1024

    /// How long to wait before `flush`, nil when nothing is unfinished. A
    /// lone escape byte is most likely the Esc key; after more of a sequence
    /// the rest is still on its way, over a slow connection for example.
    var patience: Double? {
        guard pasted == nil, !buffer.isEmpty else { return nil }
        return buffer == [0x1B] ? 0.05 : 0.5
    }

    mutating func feed(_ bytes: [UInt8]) -> [Key] {
        buffer += bytes
        return drain(final: false)
    }

    mutating func flush() -> [Key] {
        pasted == nil ? drain(final: true) : []
    }

    private mutating func drain(final: Bool) -> [Key] {
        var keys: [Key] = []
        while !buffer.isEmpty {
            if pasted != nil {
                guard let text = takePaste() else { break }
                keys.append(.paste(text))
                continue
            }
            guard let (key, length) = next(final: final) else { break }
            buffer.removeFirst(length)
            if let key { keys.append(key) }
        }
        return keys
    }

    private mutating func takePaste() -> String? {
        if let end = firstIndex(of: Self.pasteEnd, in: buffer) {
            let text = (pasted ?? []) + buffer[..<end]
            buffer.removeFirst(end + Self.pasteEnd.count)
            pasted = nil
            return String(decoding: text.prefix(Self.pasteLimit), as: UTF8.self)
        }
        // The end marker itself can be split over two reads.
        let keep = min(buffer.count, Self.pasteEnd.count - 1)
        let ready = buffer.count - keep
        if ready > 0 {
            if (pasted?.count ?? 0) < Self.pasteLimit { pasted? += buffer[..<ready] }
            buffer.removeFirst(ready)
        }
        return nil
    }

    private func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        return (0...(haystack.count - needle.count)).first { haystack[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    /// The key at the front and its length, nil while it is incomplete. A nil
    /// key with a length is input nobody asked for.
    private mutating func next(final: Bool) -> (Key?, Int)? {
        let byte = buffer[0]
        switch byte {
        case 0x1B: return escape(final: final)
        case 0x0D, 0x0A: return (.enter, 1)
        case 0x09: return (.tab, 1)
        case 0x7F, 0x08: return (.backspace, 1)
        case 0x01...0x1A: return (.control(Character(UnicodeScalar(byte + 0x60))), 1)
        case 0..<0x20: return (nil, 1)
        default: return character(at: 0, final: final)
        }
    }

    private func character(at start: Int, final: Bool) -> (Key?, Int)? {
        guard let (character, length) = decode(at: start) else { return final ? (nil, 1) : nil }
        return (character.map(Key.character), length)
    }

    /// Nil while bytes are missing, a nil character for invalid ones.
    private func decode(at start: Int) -> (Character?, Int)? {
        let first = buffer[start]
        let length: Int
        switch first {
        case 0..<0x80: return (Character(UnicodeScalar(first)), 1)
        case 0xC2...0xDF: length = 2
        case 0xE0...0xEF: length = 3
        case 0xF0...0xF4: length = 4
        default: return (nil, 1)
        }
        for offset in 1..<length {
            guard start + offset < buffer.count else { return nil }
            guard buffer[start + offset] & 0xC0 == 0x80 else { return (nil, offset) }
        }
        let text = String(decoding: buffer[start..<(start + length)], as: UTF8.self)
        guard text.unicodeScalars.count == 1, text != "\u{FFFD}" else { return (nil, length) }
        return (text.first, length)
    }

    private mutating func escape(final: Bool) -> (Key?, Int)? {
        guard buffer.count > 1 else { return final ? (.escape, 1) : nil }
        switch buffer[1] {
        case 0x1B: return (.escape, 1)
        case UInt8(ascii: "["): return controlSequence(final: final)
        case UInt8(ascii: "O"):
            guard buffer.count > 2 else { return final ? (.alt("O"), 2) : nil }
            return (Self.letterKey(buffer[2]), 3)
        case 0x20..<0x7F: return (.alt(Character(UnicodeScalar(buffer[1]))), 2)
        case 0x80...:
            guard let (character, length) = decode(at: 1) else { return final ? (.escape, 1) : nil }
            return (character.map(Key.alt), 1 + length)
        default: return (.escape, 1)
        }
    }

    private mutating func controlSequence(final: Bool) -> (Key?, Int)? {
        guard let end = buffer.indices.dropFirst(2).first(where: { !(0x20...0x3F).contains(buffer[$0]) }) else {
            // Nothing legitimate is this long.
            return final || buffer.count > 64 ? (nil, buffer.count) : nil
        }
        // A control byte aborts the sequence and counts for itself.
        guard (0x40...0x7E).contains(buffer[end]) else { return (nil, end) }
        let parameters = String(decoding: buffer[2..<end], as: UTF8.self)
        let length = end + 1
        guard buffer[end] == UInt8(ascii: "~") else {
            if buffer[end] == UInt8(ascii: "Z") { return (.backTab, length) }
            return (Self.letterKey(buffer[end]), length)
        }
        switch parameters.split(separator: ";").first {
        case "1", "7": return (.home, length)
        case "3": return (.delete, length)
        case "4", "8": return (.end, length)
        case "5": return (.pageUp, length)
        case "6": return (.pageDown, length)
        case "200":
            pasted = []
            return (nil, length)
        default: return (nil, length)
        }
    }

    private static func letterKey(_ byte: UInt8) -> Key? {
        switch byte {
        case UInt8(ascii: "A"): return .up
        case UInt8(ascii: "B"): return .down
        case UInt8(ascii: "C"): return .right
        case UInt8(ascii: "D"): return .left
        case UInt8(ascii: "H"): return .home
        case UInt8(ascii: "F"): return .end
        case UInt8(ascii: "M"): return .enter
        default: return nil
        }
    }
}
