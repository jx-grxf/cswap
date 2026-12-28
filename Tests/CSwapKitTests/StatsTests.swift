import Foundation
import Testing
@testable import CSwapKit

struct StatsTests {
    let home: TestHome
    let store: SeatStore
    let project = ".claude/projects/p"

    init() throws {
        home = try TestHome()
        store = home.store
        for name in ["work", "client"] { try store.create(slug: name) }
        for name in ["main", "work", "client"] {
            try home.writeJSON(
                ["oauthAccount": ["emailAddress": "\(name)@example.com", "accountUuid": "uuid-\(name)"]],
                to: name == "main" ? ".claude.json" : ".cswap/\(name)/.claude.json"
            )
        }
        // The accounts are older than the replies below.
        for name in ["work", "client"] {
            try FileManager.default.setAttributes([.creationDate: Self.time(-10_000)], ofItemAtPath: home.url.appendingPathComponent(".cswap/\(name)").path)
        }
    }

    /// Minutes after a fixed noon.
    static func time(_ minutes: Double) -> Date { Date(timeIntervalSince1970: 1_796_040_000 + minutes * 60) }

    private func reply(
        _ id: String, at minutes: Double, session: String = "s", input: Int = 100, cacheRead: Int = 0, model: String = "claude-opus-5-6",
        source: String = "cli"
    ) -> String {
        #"{"type":"assistant","sessionId":"\#(session)","requestId":"r-\#(id)","timestamp":"\#(Self.time(minutes).ISO8601Format())","entrypoint":"\#(source)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"output_tokens":0,"cache_read_input_tokens":\#(cacheRead)}}}"#
    }

    private func owner(_ name: String, session: String = "s") -> String {
        #"{"type":"session-owner","sessionId":"\#(session)","accountUuid":"uuid-\#(name)","organizationUuid":"o"}"#
    }

    private func write(_ lines: [String], to file: String = "s.jsonl") throws {
        try home.write(lines.joined(separator: "\n") + "\n", to: "\(project)/\(file)")
    }

    private func append(_ text: String, to file: String = "s.jsonl") throws {
        let handle = try FileHandle(forWritingTo: home.url.appendingPathComponent("\(project)/\(file)"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func prompts(_ list: [(Double, String)], in seat: String) throws {
        let lines = list.map { #"{"sessionId":"\#($1)","timestamp":\#(Self.time($0).timeIntervalSince1970 * 1000)}"# }
        try home.write(lines.joined(separator: "\n") + "\n", to: "\(seat == "main" ? ".claude" : ".cswap/\(seat)")/history.jsonl")
    }

    private func stats(timeZone: String = "UTC") -> StatsStore {
        var stats = StatsStore(seats: store)
        stats.timeZone = TimeZone(identifier: timeZone)
        return stats
    }

    private func tokens(_ snapshot: StatsSnapshot?) -> [String: Int] {
        (snapshot?.rows ?? []).reduce(into: [:]) { $0[$1.bucket.rawValue, default: 0] += $1.tokens.total }
    }

    // MARK: Attribution

    @Test func ownerLineCountsForWhatFollows() throws {
        try write([owner("work"), reply("a", at: 0), owner("client"), reply("b", at: 10, input: 7), reply("c", at: 11, input: 1)])
        #expect(tokens(stats().refresh()) == ["work": 100, "client": 8])
    }

    @Test func ownerLineBeatsHistoryAndTheTimeBeforeAccounts() throws {
        try prompts([(0, "s")], in: "main")
        try write([owner("work"), reply("a", at: -20_000), reply("b", at: 1)])
        #expect(tokens(stats().refresh()) == ["work": 200])
    }

    @Test func movedSessionKeepsNamingItsFirstOwner() throws {
        try prompts([(0, "s")], in: "work")
        try prompts([(10, "s")], in: "client")
        try write([owner("work"), reply("a", at: 1), owner("work"), reply("b", at: 11, input: 5)])
        #expect(tokens(stats().refresh()) == ["work": 100, "client": 5])
    }

    @Test func ownerLineAfterTheLastPromptIsNewer() throws {
        try prompts([(0, "s")], in: "work")
        try prompts([(10, "s")], in: "client")
        try write([owner("client"), reply("a", at: 11), owner("work"), reply("b", at: 20, input: 5)])
        #expect(tokens(stats().refresh()) == ["client": 100, "work": 5])
    }

    @Test func subagentsBelongToTheOwnerOfTheirSession() throws {
        // The folder sorts before the session's own file.
        try write([reply("sub1", at: 2, input: 1), reply("sub2", at: 12, input: 2)], to: "s/subagents/agent-1.jsonl")
        try write([owner("work"), reply("a", at: 1), owner("client"), reply("b", at: 11)])
        #expect(tokens(stats().refresh()) == ["work": 101, "client": 102])
    }

    @Test func ownerLineWaitsForItsReplyAcrossRefreshes() throws {
        try write([owner("work"), reply("a", at: 0), owner("client")])
        #expect(tokens(stats().refresh()) == ["work": 100])
        try append(reply("b", at: 5, input: 3) + "\n")
        #expect(tokens(stats().refresh()) == ["work": 100, "client": 3])
        try append(reply("c", at: 6, input: 3) + "\n")
        #expect(tokens(stats().refresh()) == ["work": 100, "client": 6])
    }

    @Test func olderEvidenceDecidesWithoutOwnerLines() throws {
        try prompts([(0, "typed")], in: "client")
        try write([reply("a", at: 1, session: "typed")], to: "typed.jsonl")
        try write([reply("b", at: 1, session: "script")], to: "script.jsonl")
        try write([reply("c", at: -20_000, session: "old")], to: "old.jsonl")
        #expect(tokens(stats().refresh()) == ["client": 100, "~unassigned": 100, "~before": 100])
    }

    @Test func removedAccountKeepsItsUsageAndGoesOnUnderItsName() throws {
        try prompts([(0, "s")], in: "work")
        try write([owner("work"), reply("a", at: 1)])
        _ = stats().refresh()
        try store.remove(try #require(store.seat(named: "work")))
        try append(reply("b", at: 5) + "\n")
        let snapshot = stats().refresh()
        #expect(tokens(snapshot) == ["work": 200])
        #expect(snapshot.removedSeats == ["work"])
    }

    @Test func transcriptsInAnUnsharedFolderBelongToTheirAccount() throws {
        try FileManager.default.removeItem(at: home.url.appendingPathComponent(".cswap/work/projects"))
        try home.write(reply("a", at: 0) + "\n", to: ".cswap/work/projects/p/s.jsonl")
        #expect(tokens(stats().refresh()) == ["work": 100])
    }

    // MARK: Counting

    @Test func replyCountsOnceAcrossLinesAndFiles() throws {
        try write([reply("a", at: 0, input: 2), reply("a", at: 0, input: 100), reply("b", at: 1)])
        try write([reply("a", at: 0), reply("c", at: 2)], to: "fork.jsonl")
        let snapshot = stats().refresh()
        #expect(snapshot.rows.reduce(0) { $0 + $1.messages } == 3)
        #expect(tokens(snapshot).values.reduce(0, +) == 300)
    }

    @Test func halfWrittenLineIsReadLater() throws {
        let line = reply("b", at: 1)
        try write([reply("a", at: 0)])
        try append(String(line.prefix(40)))
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 100)
        try append(String(line.dropFirst(40)) + "\n")
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 200)
    }

    @Test func linesLongerThanAChunkAndDamagedOnesAreFine() throws {
        let pasted = #"{"type":"user","text":""# + String(repeating: "x", count: 3 << 20) + "\"}"
        try write([reply("a", at: 0), pasted, "{ damaged \"type\":\"assistant\" \"usage\"", "", reply("b", at: 1)])
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 200)
    }

    // MARK: History

    @Test func deletedTranscriptStaysCounted() throws {
        try write([owner("work"), reply("a", at: 0)])
        _ = stats().refresh()
        try FileManager.default.removeItem(at: home.url.appendingPathComponent("\(project)/s.jsonl"))
        #expect(tokens(stats().refresh()) == ["work": 100])
        #expect(tokens(stats().cached()) == ["work": 100])
    }

    @Test func rewrittenTranscriptLosesAndDoublesNothing() throws {
        try write([reply("a", at: 0), reply("b", at: 1), reply("c", at: 2)])
        _ = stats().refresh()
        try write([reply("b", at: 1), reply("d", at: 3)])
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 400)
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 400)
    }

    @Test func daysFollowTheTimeZone() throws {
        try write([reply("a", at: 0), reply("b", at: 11.5 * 60)])
        #expect(Set(stats().refresh().rows.map(\.day)) == ["2026-11-30"])
        try FileManager.default.removeItem(at: home.url.appendingPathComponent("\(project)/s.jsonl"))
        let travelled = stats(timeZone: "Asia/Kolkata").refresh()
        #expect(Set(travelled.rows.map(\.day)) == ["2026-11-30", "2026-12-01"])
        #expect(tokens(travelled).values.reduce(0, +) == 200)
    }

    @Test func damagedCacheFallsBackToThePreviousOne() throws {
        try write([reply("a", at: 0)])
        _ = stats().refresh()
        _ = stats().refresh()
        try FileManager.default.removeItem(at: home.url.appendingPathComponent("\(project)/s.jsonl"))
        try home.write("{\"version\":8,", to: ".cswap/.stats/usage.json")
        #expect(tokens(stats().cached()).values.reduce(0, +) == 100)
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 100)
        #expect(home.exists(".cswap/.stats/usage.unreadable.json"))
    }

    @Test func cacheOfANewerVersionIsKept() throws {
        try home.write(#"{"version":99,"x":1}"#, to: ".cswap/.stats/usage.json")
        try write([reply("a", at: 0)])
        #expect(tokens(stats().refresh()).values.reduce(0, +) == 100)
        #expect(try home.text(".cswap/.stats/usage.v99.json") == #"{"version":99,"x":1}"#)
    }

    /// Version 7 was never released, but it is on the maintainer's disk.
    @Test func version7IsMigrated() throws {
        try write([owner("client"), reply("a", at: 0), reply("b", at: 1)])
        try write([reply("c", at: 0, session: "t", input: 9)], to: "t.jsonl")
        let folder = FolderBindingStore.canonical(home.url.appendingPathComponent(project))
        func file(_ name: String, session: String, bucket: String, tokens: Int, ids: [String]) throws -> [String: Any] {
            var info = stat()
            stat("\(folder)/\(name)", &info)
            let hashes = ids.map { TranscriptParser.fnv1a("\($0)|r-\($0)").littleEndian }.withUnsafeBufferPointer { Data(buffer: $0) }
            let date = Self.time(0).timeIntervalSince1970
            return [
                "inode": Int(info.st_ino), "offset": Int(info.st_size), "hashes": hashes.base64EncodedString(), "rawTokens": [String: Int](),
                "rows": [["bucket": bucket, "day": "2026-11-30", "model": "claude-opus-5-6", "messages": ids.count, "source": "cli",
                          "tokens": ["input": tokens, "output": 0, "cacheRead": 0, "cacheWrite5m": 0, "cacheWrite1h": 0]] as [String: Any]],
                "sessions": [["id": session, "bucket": bucket, "first": date, "last": date, "messages": ids.count] as [String: Any]],
            ]
        }
        try home.writeJSON([
            "version": 7, "timeZone": "Europe/Vienna", "accountOwners": [String: String](), "configOwners": [String: String](), "claudeDaily": [String: Int](),
            "files": [
                // Read again: the owner line corrects it.
                "\(folder)/s.jsonl": try file("s.jsonl", session: "s", bucket: "~unassigned", tokens: 200, ids: ["a", "b"]),
                // Read again: only the old cache knows whose it is.
                "\(folder)/t.jsonl": try file("t.jsonl", session: "t", bucket: "work", tokens: 9, ids: ["c"]),
                // Deleted since.
                "\(folder)/gone.jsonl": try file("gone.jsonl", session: "g", bucket: "work", tokens: 1000, ids: ["g"]),
            ],
        ] as [String: Any], to: ".cswap/.stats/usage.json")

        #expect(tokens(stats().cached()) == ["~unassigned": 200, "work": 1009])
        #expect(tokens(stats().refresh()) == ["client": 200, "work": 1009])
        #expect(tokens(stats().refresh()) == ["client": 200, "work": 1009])
        #expect(home.exists(".cswap/.stats/usage.v7.json"))
    }

    // MARK: Claude Code's own totals

    private func deleted(claude days: [String: Int]) throws -> [String: Int] {
        try home.writeJSON([
            "lastComputedDate": days.keys.max()!,
            "dailyModelTokens": days.map { ["date": $0.key, "tokensByModel": ["claude-opus-5-6": $0.value]] as [String: Any] },
        ] as [String: Any], to: ".claude/stats-cache.json")
        return stats().refresh().rows.filter { $0.bucket == .deletedTranscripts }.reduce(into: [:]) { $0[$1.day] = $1.tokens.total }
    }

    /// 10M tokens on the day that still has its transcripts, on two lines.
    private func writeKnownDay() throws { try write([reply("a", at: 0, input: 10_000_000), reply("a", at: 0, input: 10_000_000)]) }

    @Test func oldTotalsCountEachReplyTwice() throws {
        try writeKnownDay()
        #expect(try deleted(claude: ["2026-11-30": 20_000_000, "2026-11-10": 8_000_000]) == ["2026-11-10": 4_000_000])
    }

    @Test func newTotalsCountOnce() throws {
        try writeKnownDay()
        // 2.1.354 corrected the day it could and kept the one it couldn't.
        #expect(try deleted(claude: ["2026-11-30": 10_000_000, "2026-11-10": 8_000_000, "2026-12-22": 6_000_000])
            == ["2026-11-10": 4_000_000, "2026-12-22": 6_000_000])
    }

    @Test func correctionAfterTheFirstScanIsNotCountedAsNewUsage() throws {
        try writeKnownDay()
        _ = try deleted(claude: ["2026-11-30": 20_000_000, "2026-11-10": 8_000_000])
        #expect(try deleted(claude: ["2026-11-30": 10_000_000, "2026-11-10": 8_000_000]) == ["2026-11-10": 4_000_000])
    }

    // MARK: Prices

    private static let list = Data("""
    {"claude-haiku-5-5": {"input_cost_per_token": 1e-7, "output_cost_per_token": 5e-7, "cache_read_input_token_cost": 1e-8,
      "input_cost_per_token_above_100k_tokens": 5e-7, "output_cost_per_token_above_100k_tokens": 2.5e-6, "cache_read_input_token_cost_above_100k_tokens": 5e-8},
     "claude-opus-5-6": {"input_cost_per_token": 5e-6, "output_cost_per_token": 25e-6}}
    """.utf8)

    @Test func longPromptsCostMoreWhereTheModelSaysSo() throws {
        let model = "claude-haiku-5-5-20261001"
        try write([
            reply("a", at: 0, input: 100_000, model: model),
            reply("b", at: 1, input: 1, cacheRead: 100_000, model: model),
            reply("c", at: 2, input: 200_000),
        ])
        let snapshot = stats().refresh()
        let prices = try #require(PriceBook.parse(Self.list))
        func cost(_ name: String) throws -> Double {
            try #require(prices.price(for: name)).cost(of: snapshot.rows.filter { $0.model == name })
        }
        #expect(abs(try cost(model) - (100_000 * 1e-7 + 1 * 5e-7 + 100_000 * 5e-8)) < 1e-12)
        #expect(abs(try cost("claude-opus-5-6") - 200_000 * 5e-6) < 1e-12)
    }

    @Test func listSavedByAnOlderVersionStaysUsable() throws {
        let old = #"{"fetchedAt": 1, "prices": {"claude-opus-5-6": {"input": 1, "output": 2, "cacheRead": 3, "cacheWrite5m": 4, "cacheWrite1h": 5}}}"#
        try home.write(old, to: ".cswap/.stats/prices.json")
        let book = PriceStore(stats: stats()).cached()
        #expect(book.price(for: "claude-opus-5-6")?.output == 2)
        #expect(book.format == nil)
    }
}
