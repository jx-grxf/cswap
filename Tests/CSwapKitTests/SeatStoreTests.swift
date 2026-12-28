import Foundation
import Testing
@testable import CSwapKit

struct SeatStoreTests {
    let home: TestHome
    let store: SeatStore

    init() throws {
        home = try TestHome()
        store = home.store
    }

    // MARK: Transcripts

    @Test func transcriptsAreSharedBeforeMainHasAny() throws {
        let seat = try store.create(slug: "work")
        #expect(home.isLink(".cswap/work/projects"))
        try home.write("{}\n", to: ".cswap/work/projects/p/session.jsonl")

        try store.remove(seat)
        #expect(home.exists(".claude/projects/p/session.jsonl"))
        #expect(!home.exists(".cswap/work"))
    }

    @Test func ownTranscriptsAreReportedAndLeftAlone() throws {
        try home.write("own", to: ".cswap/work/projects/p/session.jsonl")
        try home.write("notes", to: ".cswap/work/CLAUDE.md")
        try home.write("{}", to: ".cswap/work/history.jsonl")
        try home.folder(".cswap/work/skills")
        try home.write("shared", to: ".claude/projects/q/other.jsonl")
        let seat = try #require(store.seat(named: "work"))

        #expect(try store.sync(seat).conflicts == ["projects"])
        #expect(try home.text(".cswap/work/projects/p/session.jsonl") == "own")
        #expect(!home.exists(".claude/projects/p"))
        #expect(store.unsharedItems(of: seat) == ["projects", "CLAUDE.md"])
    }

    @Test func linkedDataIsNotReported() throws {
        try home.write("notes", to: ".claude/CLAUDE.md")
        try home.write("{}", to: ".claude/settings.json")
        #expect(store.unsharedItems(of: try store.create(slug: "work")).isEmpty)
        #expect(store.unsharedItems(of: store.mainSeat).isEmpty)
    }

    @Test func emptyFolderBecomesALink() throws {
        try home.folder(".cswap/work/projects")
        let report = try store.sync(try #require(store.seat(named: "work")))
        #expect(report.linked.contains("projects"))
        #expect(home.isLink(".cswap/work/projects"))
    }

    @Test(arguments: ["rules", "workflows", "agent-memory"])
    func newerFoldersAreShared(_ name: String) throws {
        try home.write("x", to: ".claude/\(name)/file.md")
        try store.create(slug: "work")
        #expect(home.isLink(".cswap/work/\(name)"))
    }

    // MARK: Accounts

    @Test func nameThatBecameACommandStaysVisible() throws {
        try home.folder(".cswap/stats")
        #expect(store.seats().map(\.slug) == ["main", "stats"])
        #expect(throws: SeatStore.SeatError.self) { try store.create(slug: "desktop") }
        #expect(store.nameProblem("desktop") != nil)
    }

    @Test func failedCreateLeavesNothing() throws {
        struct SyncFailed: Error {}
        #expect(throws: SyncFailed.self) { try store.create(slug: "work") { _ in throw SyncFailed() } }
        #expect(store.seats().map(\.slug) == ["main"])
        #expect(store.nameProblem("work") == nil)
    }

    @Test func removingAnAccountDropsItsFoldersAndDefault() throws {
        let seat = try store.create(slug: "work")
        try store.setDefault(seat)
        try FolderBindingStore(seats: store).bind(home.url, to: "work")
        try store.remove(seat)
        #expect(FolderBindingStore(seats: store).all().isEmpty)
        #expect(store.defaultSeat().isMain)
    }

    @Test func choiceReturnsAfterATemporaryDefault() throws {
        let work = try store.create(slug: "work")
        let client = try store.create(slug: "client")
        try store.setDefault(work)
        try store.setTemporaryDefault(client)
        #expect(store.defaultSeat() == client)
        #expect(store.preferredSeat() == work)
        try store.remove(client)
        #expect(store.defaultSeat() == work)
    }

    @Test func legacyRootIsKept() throws {
        try home.folder(".claude-seats/work")
        #expect(store.usesLegacyRoot)
        #expect(store.seats().map(\.slug) == ["main", "work"])
    }

    // MARK: /swap

    @Test func swapCommandIsHiddenFromTheModel() throws {
        #expect(try store.installSwapCommand())
        #expect(try home.text(".claude/commands/swap.md").contains("disable-model-invocation: true"))
        #expect(try store.installSwapCommand())
    }

    @Test func ownSwapCommandStays() throws {
        let latin1 = Data([0x4D, 0xFC, 0x6C, 0x6C, 0x0A])
        let file = try home.write(latin1, to: ".claude/commands/swap.md")
        #expect(try !store.installSwapCommand())
        #expect(try Data(contentsOf: file) == latin1)
    }

    @Test func swapCommandIsWrittenThroughALink() throws {
        let real = try home.write("<!-- managed by cswap -->", to: "dotfiles/swap.md")
        try home.link(".claude/commands/swap.md", to: real)
        #expect(try store.installSwapCommand())
        #expect(home.isLink(".claude/commands/swap.md"))
        #expect(try home.text("dotfiles/swap.md").contains("cswap move"))
    }
}
