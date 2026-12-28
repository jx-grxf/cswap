/// A one-line input edited at its end.
struct TextField: Equatable {
    var text = ""
    var limit = 512

    /// Returns whether the key belonged to the field.
    mutating func handle(_ key: Key) -> Bool {
        switch key {
        case let .character(character): append(String(character))
        case let .paste(pasted): append(pasted.trimmingNewlines)
        case .backspace: if !text.isEmpty { text.removeLast() }
        case .control("u"): text = ""
        case .control("w"):
            while let last = text.last, last == " " || last == "/" { text.removeLast() }
            while let last = text.last, last != " ", last != "/" { text.removeLast() }
        default: return false
        }
        return true
    }

    private mutating func append(_ addition: String) {
        text = String((text + TextWidth.printable(addition)).prefix(limit))
    }
}

private extension String {
    var trimmingNewlines: String {
        var text = Substring(self)
        while let last = text.last, last.isNewline { text.removeLast() }
        while let first = text.first, first.isNewline { text.removeFirst() }
        return String(text)
    }
}
