import Foundation
import Testing
@testable import CSwapKit

struct FolderBindingTests {
    let home: TestHome
    let store: SeatStore
    let bindings: FolderBindingStore

    init() throws {
        home = try TestHome()
        store = home.store
        bindings = FolderBindingStore(seats: store)
        for name in ["work", "client"] { try store.create(slug: name) }
    }

    @Test func closestFolderWins() throws {
        let project = try home.folder("Projects/app/Sources")
        try bindings.bind(home.url.appendingPathComponent("Projects"), to: "work")
        try bindings.bind(home.url.appendingPathComponent("Projects/app"), to: "client")

        #expect(store.seat(startingIn: project).seat.slug == "client")
        #expect(store.seat(startingIn: home.url.appendingPathComponent("Projects/other")).seat.slug == "work")
    }

    @Test func folderWithTheSamePrefixIsNotBelow() throws {
        try bindings.bind(try home.folder("app"), to: "work")
        let start = store.seat(startingIn: try home.folder("app-two"))
        #expect(start.seat.isMain)
        #expect(start.binding == nil)
    }

    @Test func defaultDecidesWithoutBinding() throws {
        try store.setDefault(try #require(store.seat(named: "work")))
        #expect(store.seat(startingIn: home.url).seat.slug == "work")
    }

    @Test func bindingWinsOverTheDefault() throws {
        let folder = try home.folder("client project")
        try store.setDefault(try #require(store.seat(named: "work")))
        try bindings.bind(folder, to: "client")
        let start = store.seat(startingIn: folder)
        #expect(start.seat.slug == "client")
        #expect(start.binding?.slug == "client")
    }

    @Test func bindingOfAMissingAccountFallsBackToTheDefault() throws {
        let folder = try home.folder("old")
        try bindings.bind(folder, to: "gone")
        let start = store.seat(startingIn: folder)
        #expect(start.seat.isMain)
        #expect(start.binding == nil)
    }

    @Test func linkedFolderIsTheSameFolder() throws {
        let folder = try home.folder("real")
        try home.link("shortcut", to: folder)
        try bindings.bind(home.url.appendingPathComponent("shortcut"), to: "work")
        #expect(store.seat(startingIn: folder).seat.slug == "work")
    }

    @Test func deletedFolderCanBeUnbound() throws {
        let folder = try home.folder("temporary")
        try bindings.bind(folder, to: "work")
        try FileManager.default.removeItem(at: folder)
        try bindings.unbind(folder)
        #expect(bindings.all().isEmpty)
    }

    @Test func rebindingReplaces() throws {
        let folder = try home.folder("a")
        try bindings.bind(folder, to: "work")
        try bindings.bind(folder, to: "client")
        #expect(bindings.all().map(\.slug) == ["client"])
    }

    @Test func unreadableFileIsNotOverwritten() throws {
        let file = try home.write("not json", to: ".cswap/.folders.json")
        #expect(throws: SafeFile.Unreadable.self) { try bindings.bind(home.url, to: "work") }
        #expect(try String(contentsOf: file, encoding: .utf8) == "not json")
    }

    @Test func parallelWritersKeepEachOthersBindings() async throws {
        let folders = try (0..<20).map { try home.folder("p\($0)") }
        await withTaskGroup(of: Void.self) { group in
            for folder in folders { group.addTask { [bindings] in try? bindings.bind(folder, to: "work") } }
        }
        #expect(bindings.all().count == 20)
    }
}
