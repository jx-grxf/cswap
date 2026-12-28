import Foundation
import Testing
@testable import CSwapKit

struct SessionMoverTests {
    let home: TestHome
    let store: SeatStore

    init() throws {
        home = try TestHome()
        store = home.store
        for name in ["work", "client", "spare"] { try store.create(slug: name) }
        for name in ["main", "work", "client", "spare"] { try logIn(name) }
    }

    private func logIn(_ slug: String, as email: String? = nil) throws {
        let folder = slug == "main" ? ".claude" : ".cswap/\(slug)"
        try home.writeJSON(["claudeAiOauth": ["accessToken": "fake", "expiresAt": 1000]], to: "\(folder)/.credentials.json")
        try home.writeJSON(
            ["oauthAccount": ["emailAddress": email ?? "\(slug)@example.com"]],
            to: slug == "main" ? ".claude.json" : "\(folder)/.claude.json"
        )
    }

    private func mover(in slug: String = "work", environment: [String: String] = [:]) -> SessionMover {
        var env = environment
        if slug != "main" { env["CLAUDE_CONFIG_DIR"] = store.root.appendingPathComponent(slug).path }
        var mover = SessionMover(store: store, environment: env)
        mover.reader.usesKeychain = false
        // Never a real window on the screen of whoever runs the tests.
        mover.openWindow = { _, _ in throw TerminalLauncher.OpenFailed(detail: "in a test") }
        return mover
    }

    private func usage(_ percent: [String: Double], models: [String: [String: Double]] = [:]) -> [String: UsageSnapshot] {
        Dictionary(uniqueKeysWithValues: percent.map { slug, used in
            (slug, UsageSnapshot(five: used, models: models[slug] ?? [:], email: "\(slug)@example.com"))
        })
    }

    // MARK: Target

    @Test func defaultWinsWhileItHasRoom() throws {
        let target = try mover().target(named: nil, usage: usage(["main": 90, "client": 5]))
        #expect(target.isMain)
    }

    @Test func bestAccountWhenTheDefaultIsFull() throws {
        let target = try mover().target(named: nil, usage: usage(["main": 100, "client": 50, "spare": 20]))
        #expect(target.slug == "spare")
    }

    @Test func savedPolicyDecides() throws {
        try SettingsStore(seats: store).update { $0.limits = LimitPolicy(threshold: 40, model: "Fable") }
        let readings = usage(["main": 45, "client": 10, "spare": 30], models: ["client": ["Fable": 100]])
        #expect(try mover().target(named: nil, usage: readings).slug == "spare")
    }

    @Test func accountWithoutNumbersBeatsFullOnes() throws {
        #expect(try mover().target(named: nil, usage: usage(["main": 100, "client": 100])).slug == "spare")
    }

    @Test func saysSoWhenEveryAccountIsFull() throws {
        #expect(throws: SessionMover.MoveError.self) {
            try mover().target(named: nil, usage: usage(["main": 100, "client": 100, "spare": 99]))
        }
    }

    @Test func namesTheAccountThatHasRoomFirst() throws {
        var readings = usage(["main": 100, "client": 100, "spare": 100])
        for (slug, hours) in ["main": 5.0, "client": 2, "spare": 30] {
            readings[slug]?.fiveHour = UsageWindow(utilization: 100, resetsAt: Date(timeIntervalSinceNow: hours * 3600))
        }
        // Its weekly limit is full for longer than the 5-hour one.
        readings["client"]?.sevenDay = UsageWindow(utilization: 100, resetsAt: Date(timeIntervalSinceNow: 90 * 3600))
        do {
            _ = try mover().target(named: nil, usage: readings)
            Issue.record("expected an error")
        } catch let SessionMover.MoveError.allAtLimit(next, _) {
            #expect(next == "main")
        }
    }

    @Test func sameLoginIsNoTarget() throws {
        try logIn("main", as: "WORK@example.com")
        #expect(try mover().target(named: nil, usage: usage(["client": 80, "spare": 70])).slug == "spare")
    }

    // MARK: Moving a running session

    /// A process that looks like Claude Code to `ps`, with its session record.
    private func startSession(_ id: String = "session-1", environment: [String: String] = [:]) throws -> (Process, RunningSession) {
        let claude = home.url.appendingPathComponent("bin/claude")
        if !home.exists("bin/claude") { try home.link("bin/claude", to: URL(fileURLWithPath: "/bin/sleep")) }
        let process = Process()
        process.executableURL = claude
        process.arguments = ["60"]
        process.environment = environment
        try process.run()
        try home.writeJSON(["pid": Int(process.processIdentifier), "sessionId": id, "cwd": home.url.path], to: ".cswap/work/sessions/\(process.processIdentifier).json")
        let work = try #require(store.seat(named: "work"))
        return (process, try #require(store.runningSessions(of: work).first))
    }

    @Test func oldSessionEndsOnceTheWindowTookOver() throws {
        let (process, session) = try startSession()
        defer { process.terminate() }
        var mover = mover()
        let log = home.url.appendingPathComponent("log").path
        // Runs the command the way the new window would.
        mover.openWindow = { command, folder in
            let window = Process()
            window.executableURL = URL(fileURLWithPath: "/bin/zsh")
            window.arguments = ["-fc", "_cswap_session() { printf '%s\\n' \"$@\" > '\(log)'; }; \(command)"]
            try window.run()
        }
        let handoff = try mover.move(session, to: try #require(store.seat(named: "client")), cliPath: "/none")
        #expect(handoff == .newWindow)
        process.waitUntilExit()
        #expect(process.terminationReason == .uncaughtSignal)
        for _ in 0..<100 where !home.exists("log") { usleep(50_000) }
        usleep(50_000)
        #expect(try home.text("log") == "client\n--\n--resume\nsession-1\n")
    }

    @Test func sessionGoesOnWhenNoWindowOpens() throws {
        let (process, session) = try startSession()
        defer { process.terminate() }
        var mover = mover()
        mover.windowTimeout = 0.2
        mover.openWindow = { _, _ in }
        let client = try #require(store.seat(named: "client"))
        #expect(throws: SessionMover.MoveError.self) { try mover.move(session, to: client, cliPath: "/none") }
        #expect(process.isRunning)

        mover.openWindow = { _, _ in throw TerminalLauncher.OpenFailed(detail: "") }
        #expect(throws: TerminalLauncher.OpenFailed.self) { try mover.move(session, to: client, cliPath: "/none") }
        #expect(process.isRunning)
    }

    @Test func windowThatOpensTooLateResumesNothing() throws {
        let command = SessionMover.windowCommand(words: ["client", "--", "--resume", "x"], ticket: home.url.path + "/gone", oldPID: getpid(), cliPath: "/usr/bin/touch")
        let output = Subprocess.run("/bin/bash", ["-c", "cd '\(home.url.path)'; _cswap_session() { touch resumed; }; " + command])
        #expect(output.text.contains("too late"))
        #expect(!home.exists("resumed"))
    }

    @Test func sessionInAWrapperShellGetsAHandoff() throws {
        let (process, session) = try startSession()
        defer { process.terminate() }
        let claude = try #require(ProcessTable.current().entries[session.pid])
        let client = try #require(store.seat(named: "client"))
        let handoff = try mover().handOff(
            claude: claude, sessionID: session.sessionId, shellPID: getpid(), workingDirectory: nil, to: client, cliPath: "/none"
        )
        #expect(handoff == .sameTab)
        #expect(try home.text(".cswap/.handoff/\(getpid())") == "client\n--\n--resume\nsession-1\n")
        process.waitUntilExit()
    }

    // MARK: Account dialog

    @Test func onlyTheResumeAfterAMoveSkipsTheDialog() throws {
        let client = try #require(store.seat(named: "client")), work = try #require(store.seat(named: "work"))
        func skipsDialog(_ seat: Seat, _ arguments: [String]) -> Bool {
            ClaudeLauncher.launchEnvironment(seat: seat, arguments: arguments, store: store, base: [:])[ClaudeLauncher.accountDialogSwitch] == "1"
        }
        try store.noteMove(of: "session-1", to: client)
        #expect(skipsDialog(client, []) == false)
        #expect(skipsDialog(client, ["--resume", "other"]) == false)
        #expect(skipsDialog(work, ["--resume", "session-1"]) == false)
        #expect(skipsDialog(client, ["--resume", "session-1"]) == true)
        #expect(skipsDialog(client, ["--resume", "session-1"]) == false)
    }

    @Test func oldMoveIsForgotten() throws {
        let client = try #require(store.seat(named: "client"))
        try store.noteMove(of: "session-1", to: client)
        let note = store.handoffDirectory.appendingPathComponent("moved-session-1")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: note.path)
        #expect(!store.takeMove(of: "session-1", to: client))
    }
}

struct ProcessSignalTests {
    /// Signal 0 only asks whether a process is there.
    @Test(arguments: [0, 1, -1, -500])
    func neverReachesMoreThanOneProcess(_ pid: pid_t) {
        #expect(!ProcessSignal.send(0, to: pid))
        #expect(!ProcessSignal.isRunning(pid))
    }

    @Test func seesARunningProcess() { #expect(ProcessSignal.isRunning(getpid())) }
}

struct SubprocessTests {
    @Test func bigOutputDoesNotBlock() {
        let result = Subprocess.run("/bin/sh", ["-c", "head -c 3000000 /dev/zero; head -c 3000000 /dev/zero >&2; exit 4"])
        #expect(result.stdout.count == 3_000_000 && result.stderr.count == 3_000_000 && result.exitCode == 4)
    }

    @Test func slowToolIsStopped() {
        let start = Date()
        let result = Subprocess.run("/bin/sleep", ["30"], timeout: 0.2)
        #expect(result.timedOut && !result.succeeded)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func missingToolFails() {
        #expect(!Subprocess.run("/nowhere/tool", []).succeeded)
    }
}
