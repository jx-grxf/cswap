import Foundation
import SQLite3

/// Ties sessions without a typed prompt to a seat, from apps that start
/// Claude Code themselves. Everything here only reads.
struct SessionOwners {
    /// Session id → seat, known from the claude.ai account the session ran
    /// under. Holds even before the first extra account existed.
    var byAccount: [String: String] = [:]
    /// Session id → seat, known from the config directory it ran with.
    var byConfigDir: [String: String] = [:]

    init(seats: SeatStore, seatList: [Seat]) {
        byAccount = Self.desktopSessions(seats: seats, seatList: seatList)
        byConfigDir = Self.t3Sessions(home: seats.home, seatList: seatList)
        for seat in seatList {
            for session in seats.runningSessions(of: seat) where !session.sessionId.isEmpty {
                byConfigDir[session.sessionId] = seat.slug
            }
        }
    }

    // MARK: - Claude Desktop

    /// Claude Desktop keeps `claude-code-sessions/<accountUuid>/<orgUuid>/*.json`
    /// per data folder; `cliSessionId` is the transcript's session id. An
    /// account no seat is logged in to falls back to the CSwap Desktop
    /// folder it shows up in (`Claude-cswap-<slug>`), so a removed seat keeps
    /// its name.
    static func desktopSessions(seats: SeatStore, seatList: [Seat]) -> [String: String] {
        let fm = FileManager.default
        let support = seats.home.appendingPathComponent("Library/Application Support")
        var accountToSlug: [String: String] = [:]
        for seat in seatList {
            if let uuid = seats.profile(of: seat)?.accountUUID { accountToSlug[uuid] = seat.slug }
        }

        var folders: [(URL, String?)] = [(support.appendingPathComponent("Claude"), nil)]
        let prefix = "Claude-cswap-"
        for name in ((try? fm.contentsOfDirectory(atPath: support.path)) ?? []).sorted() where name.hasPrefix(prefix) {
            folders.append((support.appendingPathComponent(name), String(name.dropFirst(prefix.count))))
        }

        // Desktop copies a session's record into every account it was shown
        // under, as an empty stub or imported from the CLI transcript. The
        // account it ran in has the turns and the latest activity.
        struct Candidate {
            var account: String
            var imported: Bool
            var turns: Int
            var lastActivity: Double

            func beats(_ other: Candidate) -> Bool {
                if imported != other.imported { return !imported }
                if turns != other.turns { return turns > other.turns }
                if lastActivity != other.lastActivity { return lastActivity > other.lastActivity }
                return account < other.account
            }
        }
        func number(_ value: Any?) -> Double {
            if let number = value as? NSNumber { return number.doubleValue }
            if let text = value as? String { return Double(text) ?? 0 }
            return 0
        }
        var best: [String: Candidate] = [:]
        for (folder, slug) in folders {
            let root = folder.appendingPathComponent("claude-code-sessions")
            for account in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                if let slug, accountToSlug[account] == nil { accountToSlug[account] = slug }
                let accountDir = root.appendingPathComponent(account)
                for org in (try? fm.contentsOfDirectory(atPath: accountDir.path)) ?? [] {
                    let orgDir = accountDir.appendingPathComponent(org)
                    for file in (try? fm.contentsOfDirectory(atPath: orgDir.path)) ?? [] where file.hasSuffix(".json") {
                        guard let data = try? Data(contentsOf: orgDir.appendingPathComponent(file)),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let cli = object["cliSessionId"] as? String
                        else { continue }
                        let candidate = Candidate(
                            account: account,
                            imported: (object["fromCliTranscript"] as? Bool) == true,
                            turns: Int(number(object["completedTurns"])),
                            lastActivity: number(object["lastActivityAt"])
                        )
                        if let current = best[cli], !candidate.beats(current) { continue }
                        best[cli] = candidate
                    }
                }
            }
        }

        return best.compactMapValues { accountToSlug[$0.account] }
    }

    // MARK: - T3 Code

    /// T3 Code runs each Claude provider with its own `CLAUDE_CONFIG_DIR`
    /// (`providerInstances.<id>.config.homePath`, `~/.claude` when empty) and
    /// records each run's Claude session id as `nativeThreadId`.
    static func t3Sessions(home: URL, seatList: [Seat]) -> [String: String] {
        let userData = home.appendingPathComponent(".t3/userdata")
        guard let data = try? Data(contentsOf: userData.appendingPathComponent("settings.json")),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let instances = settings["providerInstances"] as? [String: Any]
        else { return [:] }

        let seatByDir = Dictionary(seatList.map { ($0.configDir.resolvingSymlinksInPath().path, $0.slug) }, uniquingKeysWith: { a, _ in a })
        let mainDir = seatList.first(where: \.isMain)?.configDir.resolvingSymlinksInPath().path
        var instanceToSlug: [String: String] = [:]
        for (id, value) in instances {
            guard let instance = value as? [String: Any],
                  (instance["driver"] as? String) == "claudeAgent"
            else { continue }
            let config = instance["config"] as? [String: Any]
            var path = (config?["homePath"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let raw = path, raw.hasPrefix("~") {
                path = home.path + raw.dropFirst()
            }
            let dir = path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ?? mainDir
            if let dir, let slug = seatByDir[dir] { instanceToSlug[id] = slug }
        }
        guard !instanceToSlug.isEmpty else { return [:] }

        var db: OpaquePointer?
        let path = userData.appendingPathComponent("statev2.sqlite").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let query = """
            SELECT json_extract(payload_json, '$.nativeThreadId'), provider_instance_id
            FROM orchestration_v2_projection_run_attempts
            WHERE provider_instance_id IS NOT NULL
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }

        var result: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let sessionText = sqlite3_column_text(statement, 0),
                  let instanceText = sqlite3_column_text(statement, 1)
            else { continue }
            if let slug = instanceToSlug[String(cString: instanceText)] {
                result[String(cString: sessionText)] = slug
            }
        }
        return result
    }
}
