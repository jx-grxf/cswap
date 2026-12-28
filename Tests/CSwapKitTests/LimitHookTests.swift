import Foundation
import Testing
@testable import CSwapKit

struct LimitHookTests {
    let home: TestHome
    let hook: LimitHook
    let settings = ".claude/settings.json"

    init() throws {
        home = try TestHome()
        hook = LimitHook(seats: home.store)
    }

    private var cli: String { home.url.appendingPathComponent(".local/bin/cswap").path }

    private func entries() throws -> [[String: Any]] {
        ((try home.json(settings)["hooks"] as? [String: Any])?["StopFailure"] as? [[String: Any]]) ?? []
    }

    static let files = [
        "{\n  \"model\": \"opus\"\n}\n",
        "{\n    \"z\": 1.50,\n    \"a\": \"\\u00fc / \\\"x\\\" {[\",\n    \"hooks\": {\n        \"Stop\": [\n            { \"hooks\": [] }\n        ]\n    }\n}",
        "{\n\t\"hooks\": {\n\t\t\"StopFailure\": [\n\t\t\t{\n\t\t\t\t\"matcher\": \"rate_limit\",\n\t\t\t\t\"hooks\": [{ \"type\": \"command\", \"command\": \"say limit\" }]\n\t\t\t}\n\t\t]\n\t},\n\t\"unknownKey\": { \"deep\": [1, 2e3, null, true] }\n}\n",
        #"{"b":1,"a":[1,2],"hooks":{"PreToolUse":[]}}"#,
        #"{"b":1}"#,
        "{\n  \"hooks\": {\n    \"StopFailure\": [ {\"hooks\": []} ]\n  },\n  \"last\": 0\n}\n",
    ]

    @Test(arguments: files)
    func uninstallRestoresTheFileByteForByte(_ original: String) throws {
        try home.write(original, to: settings)
        try hook.install(cliPath: cli)
        #expect(hook.isInstalled)
        #expect(try home.text(settings) != original)
        try hook.uninstall()
        #expect(!hook.isInstalled)
        #expect(try home.text(settings) == original)
    }

    @Test func entryHasTheDocumentedShape() throws {
        try hook.install(cliPath: cli)
        let entry = try #require(try entries().first)
        #expect(entry["matcher"] as? String == "rate_limit")
        let handler = try #require((entry["hooks"] as? [[String: Any]])?.first)
        #expect(handler["type"] as? String == "command")
        #expect(handler["async"] as? Bool == true)
        #expect((handler["command"] as? String)?.contains("\"$HOME/.local/bin/cswap\" hook limit") == true)
    }

    @Test func installingTwiceKeepsOneEntry() throws {
        try home.write(Self.files[2], to: settings)
        try hook.install(cliPath: cli)
        let once = try home.text(settings)
        try hook.install(cliPath: cli)
        #expect(try home.text(settings) == once)
        try hook.install(cliPath: "/Applications/It's CSwap.app/Contents/MacOS/cswap")
        #expect(try entries().count == 2)
        try hook.uninstall()
        #expect(try home.text(settings) == Self.files[2])
    }

    @Test func handlerMovedIntoAnotherGroupIsFound() throws {
        let command = LimitHook.command(cliPath: cli, home: home.url.path)
        try home.writeJSON(["hooks": ["StopFailure": [["hooks": [["command": "say hi"], ["command": command]]]]]], to: settings)
        try hook.uninstall()
        #expect(try home.json(settings) == ["hooks": ["StopFailure": [["hooks": [["command": "say hi"]]]]]])
    }

    @Test func linkedSettingsStayALink() throws {
        let real = try home.write(Self.files[0], to: "dotfiles/claude.json")
        try home.link(settings, to: real)
        try hook.install(cliPath: cli)
        #expect(home.isLink(settings))
        #expect(try home.text("dotfiles/claude.json").contains("StopFailure"))
        #expect(try home.text(".cswap/.backups/settings.json") == Self.files[0])
    }

    @Test(arguments: ["{ // comment\n}", "{\"a\": 1,", "[]", "{\"hooks\": []}", "{\"hooks\": {\"StopFailure\": {}}}"])
    func unexpectedSettingsAreLeftAlone(_ text: String) throws {
        try home.write(text, to: settings)
        #expect(throws: LimitHook.UnexpectedSettings.self) { try hook.install(cliPath: cli) }
        #expect(try home.text(settings) == text)
    }

    @Test func uninstallWithoutSettingsDoesNothing() throws {
        try hook.uninstall()
        #expect(!home.exists(settings))
    }

    @Test(arguments: [true, false])
    func commandNeverFailsOrTalks(_ isThere: Bool) throws {
        if isThere {
            let tool = try home.write("#!/bin/sh\necho \"$@\" > \"$HOME/called\"\necho noise\necho noise >&2\nexit 3\n", to: ".local/bin/cswap")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        let result = Subprocess.run(
            "/bin/sh", ["-c", LimitHook.command(cliPath: cli, home: home.url.path)], environment: ["HOME": home.url.path]
        )
        #expect(result.exitCode == 0)
        #expect(result.stdout.isEmpty && result.stderr.isEmpty)
        #expect(isThere == home.exists("called"))
        if isThere { #expect(try home.text("called") == "hook limit\n") }
    }
}

struct LimitEventTests {
    let home: TestHome
    let store: SeatStore
    let events: LimitEventStore
    let work: Seat

    init() throws {
        home = try TestHome()
        store = home.store
        events = LimitEventStore(seats: store)
        work = try store.create(slug: "work")
    }

    private func input(_ changes: [String: Any?] = [:]) throws -> Data {
        var object: [String: Any] = [
            "session_id": "s-1", "transcript_path": home.url.appendingPathComponent("t.jsonl").path, "cwd": "/p",
            "hook_event_name": "StopFailure", "error": "rate_limit", "last_assistant_message": "API Error: Rate limit reached",
        ]
        for (key, value) in changes { object[key] = value }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// This test process stands in for Claude Code: it is certainly running.
    private func run(_ session: String = "s-1", in seat: String = ".cswap/work", _ more: [String: Any] = [:]) throws {
        try home.writeJSON(
            ["pid": Int(getpid()), "sessionId": session, "status": "idle"].merging(more) { _, new in new },
            to: "\(seat)/sessions/\(getpid()).json"
        )
    }

    private var environment: [String: String] { ["CLAUDE_CONFIG_DIR": work.configDir.path, "CLAUDE_CODE_ENTRYPOINT": "cli"] }

    @Test func recordsTheSessionWithItsAccount() throws {
        try run()
        #expect(try events.record(hookInput: input(), environment: environment))
        let event = try #require(events.pending().first)
        #expect(event.sessionID == "s-1" && event.slug == "work" && event.cwd == "/p")
    }

    @Test func recordsOnlyLimits() throws {
        #expect(try !events.record(hookInput: input(["error": "server_error"]), environment: environment))
        #expect(try !events.record(hookInput: input(["agent_id": "a"]), environment: environment))
        #expect(try !events.record(hookInput: input(["session_id": "../../x"]), environment: environment))
        #expect(try !events.record(hookInput: input(), environment: ["CLAUDE_CODE_ENTRYPOINT": "claude-desktop"]))
        #expect(try !events.record(hookInput: Data("nonsense".utf8), environment: environment))
        #expect(!home.exists(".cswap/.limits"))
    }

    @Test func endedSessionIsNotPending() throws {
        try events.record(hookInput: input(), environment: environment)
        #expect(events.pending().isEmpty)
    }

    @Test func movedSessionIsNotPending() throws {
        try events.record(hookInput: input(), environment: environment)
        try run(in: ".claude")
        #expect(events.pending().isEmpty)
    }

    @Test func newPromptEndsTheWait() throws {
        try events.record(hookInput: input(), environment: environment)
        try run("s-1", ["promptedAt": (Date().timeIntervalSince1970 + 60) * 1000])
        #expect(events.pending().isEmpty)
    }

    @Test func replyInTheTranscriptEndsTheWait() throws {
        try run()
        try events.record(hookInput: input(), environment: environment)
        let later = Date().addingTimeInterval(60).ISO8601Format()
        let error = #"{"type":"assistant","timestamp":"\#(later)","message":{"model":"<synthetic>"}}"#
        try home.write(error + "\n", to: "t.jsonl")
        #expect(events.pending().count == 1)
        try home.write(#"{"type":"assistant","timestamp":"\#(later)","message":{"model":"claude-opus-5-6"}}"# + "\n" + error + "\n", to: "t.jsonl")
        #expect(events.pending().isEmpty)
    }

    @Test func dismissedOnceIsGone() throws {
        try run()
        try events.record(hookInput: input(), environment: environment)
        try events.dismiss("s-1")
        try events.dismiss("s-1")
        #expect(events.pending().isEmpty)
    }

    @Test func newestFirst() throws {
        for (index, name) in ["a", "b"].enumerated() {
            try home.writeJSON(["pid": Int(getpid()), "sessionId": name], to: ".cswap/work/sessions/\(name).json")
            try events.record(LimitEvent(sessionID: name, slug: "work", cwd: nil, date: Date(timeIntervalSinceNow: Double(index) - 10)))
        }
        #expect(events.pending().map(\.sessionID) == ["b", "a"])
    }
}
