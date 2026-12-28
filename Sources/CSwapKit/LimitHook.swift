import Foundation

/// The hook in the shared `settings.json` that runs `cswap hook limit` when a
/// session stops at a limit. Off until the user turns it on.
public struct LimitHook: Sendable {
    public struct UnexpectedSettings: LocalizedError {
        public let path: String

        public var errorDescription: String? {
            "\(path) isn't valid JSON or its hooks look unusual, so CSwap left it unchanged. Fix the file, then try again."
        }
    }

    static let event = "StopFailure"
    static let matcher = "rate_limit"

    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    public var settingsURL: URL { seats.mainSeat.configDir.appendingPathComponent("settings.json") }

    public var isInstalled: Bool {
        guard let settings = try? SafeFile.readObject(settingsURL),
              let groups = (settings["hooks"] as? [String: Any])?[Self.event] as? [[String: Any]] else { return false }
        return groups.contains { ($0["hooks"] as? [Any] ?? []).contains(where: Self.isOurs) }
    }

    public func install(cliPath: String) throws {
        let command = Self.command(cliPath: cliPath, home: seats.home.path)
        try edit { text in
            if Self.commands(in: text) == [command] { return }
            try Self.removeOurs(from: &text)
            let group = Self.group(command: command)
            guard let hooks = try text.value(of: "hooks", in: text.root) else {
                try text.insert(key: "hooks", value: "{\n\t\"\(Self.event)\": [\n\t\t\(Self.indented(group, by: 2))\n\t]\n}", into: text.root)
                return
            }
            guard text.bytes[hooks.lowerBound] == UInt8(ascii: "{") else { throw JSONText.Malformed() }
            guard let groups = try text.value(of: Self.event, in: hooks) else {
                try text.insert(key: Self.event, value: "[\n\t\(Self.indented(group, by: 1))\n]", into: hooks)
                return
            }
            guard text.bytes[groups.lowerBound] == UInt8(ascii: "[") else { throw JSONText.Malformed() }
            try text.append(group, to: groups)
        }
    }

    /// Removes exactly the entry `install` added.
    public func uninstall() throws {
        guard SafeFile.exists(settingsURL) else { return }
        try edit(Self.removeOurs)
    }

    // MARK: - The entry

    /// Exits 0 without a word when `cswap` is gone, so an app moved to the
    /// Trash never shows up as a hook error. `$HOME` keeps a synced
    /// settings.json working on another Mac.
    static func command(cliPath: String, home: String) -> String {
        let path: String
        if cliPath.hasPrefix(home + "/"), !cliPath.dropFirst(home.count).contains(where: { "\"$`\\".contains($0) }) {
            path = "\"$HOME\(cliPath.dropFirst(home.count))\""
        } else {
            path = TerminalLauncher.shellQuoted(cliPath)
        }
        return "[ ! -x \(path) ] || \(path) hook limit >/dev/null 2>&1 || true"
    }

    private static func isOurs(_ hook: Any) -> Bool {
        guard let command = (hook as? [String: Any])?["command"] as? String else { return false }
        return command.contains("cswap") && command.contains(" hook limit")
    }

    /// `async`: Claude Code starts it and goes on without waiting.
    private static func group(command: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quoted = (try? encoder.encode(command)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        return """
        {
        \t"matcher": "\(matcher)",
        \t"hooks": [
        \t\t{
        \t\t\t"type": "command",
        \t\t\t"command": \(quoted),
        \t\t\t"async": true
        \t\t}
        \t]
        }
        """
    }

    private static func indented(_ text: String, by tabs: Int) -> String {
        text.replacingOccurrences(of: "\n", with: "\n" + String(repeating: "\t", count: tabs))
    }

    // MARK: - Editing

    private static func commands(in text: JSONText) -> [String] {
        let settings = (try? JSONSerialization.jsonObject(with: text.data)) as? [String: Any]
        let groups = (settings?["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { $0["hooks"] as? [Any] ?? [] }.filter(isOurs).compactMap { ($0 as? [String: Any])?["command"] as? String }
    }

    private static func removeOurs(from text: inout JSONText) throws {
        while try removeOne(from: &text) {}
    }

    /// Takes out one entry and whatever became empty because of it.
    private static func removeOne(from text: inout JSONText) throws -> Bool {
        let root = try text.root
        guard let hooks = try text.value(of: "hooks", in: root), text.bytes[hooks.lowerBound] == UInt8(ascii: "{"),
              let groups = try text.value(of: event, in: hooks), text.bytes[groups.lowerBound] == UInt8(ascii: "[") else { return false }
        let siblings = try text.elements(of: groups)
        for (index, group) in siblings.enumerated() where text.bytes[group.lowerBound] == UInt8(ascii: "{") {
            guard let list = try text.value(of: "hooks", in: group), text.bytes[list.lowerBound] == UInt8(ascii: "[") else { continue }
            let handlers = try text.elements(of: list)
            guard let ours = try handlers.firstIndex(where: { isOurs(try text.parsed($0)) }) else { continue }

            if handlers.count > 1 {
                text.remove(at: ours, of: handlers, in: list)
            } else if siblings.count > 1 {
                text.remove(at: index, of: siblings, in: groups)
            } else {
                let events = try text.members(of: hooks)
                if events.count > 1 {
                    text.remove(at: events.firstIndex { $0.value == groups }!, of: events.map(\.range), in: hooks)
                } else {
                    let keys = try text.members(of: root)
                    text.remove(at: keys.firstIndex { $0.value == hooks }!, of: keys.map(\.range), in: root)
                }
            }
            return true
        }
        return false
    }

    private func edit(_ change: (inout JSONText) throws -> Void) throws {
        let current = try SafeFile.read(settingsURL)
        let isBlank = current?.allSatisfy { [0x20, 0x09, 0x0A, 0x0D].contains($0) } ?? true
        do {
            var text = try JSONText(isBlank ? Data("{}\n".utf8) : current!)
            let before = text.data
            try change(&text)
            guard text.data != before else { return }
            try Self.check(before: before, after: text.data)
            try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SafeFile.backUp(settingsURL, in: seats.root.appendingPathComponent(".backups"))
            try SafeFile.write(text.data, to: settingsURL)
        } catch is JSONText.Malformed {
            throw UnexpectedSettings(path: settingsURL.path)
        }
    }

    /// Last look before writing: without our entry both versions must be the
    /// same settings.
    private static func check(before: Data, after: Data) throws {
        func others(_ data: Data) throws -> NSDictionary {
            guard var settings = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw JSONText.Malformed() }
            guard var hooks = settings["hooks"] as? [String: Any], let groups = hooks[event] as? [Any] else { return settings as NSDictionary }
            let kept = groups.compactMap { element -> Any? in
                guard var group = element as? [String: Any], let handlers = group["hooks"] as? [Any] else { return element }
                group["hooks"] = handlers.filter { !isOurs($0) }
                return handlers.contains(where: isOurs) && (group["hooks"] as? [Any])?.isEmpty == true ? nil : group
            }
            hooks[event] = kept.isEmpty ? nil : kept
            settings["hooks"] = hooks.isEmpty ? nil : hooks
            return settings as NSDictionary
        }
        guard try others(before).isEqual(others(after)) else { throw JSONText.Malformed() }
    }
}
