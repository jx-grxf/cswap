import Foundation
import Testing
@testable import CSwapKit

extension UsageSnapshot {
    /// Percent used, windows that reset in an hour.
    init(five: Double?, seven: Double? = nil, models: [String: Double] = [:], fetchedAt: Date = Date(), email: String? = nil, resetsIn: TimeInterval = 3600) {
        func window(_ value: Double) -> UsageWindow { UsageWindow(utilization: value, resetsAt: Date(timeIntervalSinceNow: resetsIn)) }
        self.init(
            fiveHour: five.map(window), sevenDay: seven.map(window),
            scoped: models.map { ScopedUsage(name: $0.key, window: window($0.value)) }, fetchedAt: fetchedAt, accountEmail: email
        )
    }
}

struct AccountPickerTests {
    private func account(_ slug: String, email: String? = nil, loggedIn: Bool = true) -> Account {
        Account(seat: Seat(slug: slug, configDir: URL(fileURLWithPath: "/seats/\(slug)")), email: email ?? "\(slug)@example.com", isLoggedIn: loggedIn)
    }

    private func best(_ usage: [String: UsageSnapshot], among accounts: [Account]? = nil, otherThan current: Account? = nil, policy: LimitPolicy = LimitPolicy()) -> String? {
        AccountPicker.best(among: accounts ?? usage.keys.sorted().map { account($0) }, usage: usage, otherThan: current, policy: policy)?.id
    }

    @Test func fullestWindowDecides() {
        #expect(best(["a": .init(five: 10, seven: 95), "b": .init(five: 60, seven: 20)]) == "b")
    }

    @Test func modelLimitCountsOnlyWhenChosen() {
        let usage: [String: UsageSnapshot] = ["a": .init(five: 5, seven: 5, models: ["Fable": 100]), "b": .init(five: 50, seven: 50, models: ["Fable": 10])]
        #expect(best(usage) == "a")
        #expect(best(usage, policy: LimitPolicy(model: "fable")) == "b")
        #expect(best(usage, policy: LimitPolicy(model: "Unknown")) == "a")
    }

    @Test func thresholdIsWhereAnAccountIsFull() {
        let below = UsageSnapshot(five: 98.9), at = UsageSnapshot(five: 99), lower = UsageSnapshot(five: 80)
        #expect(AccountPicker.isExhausted(below) == false)
        #expect(AccountPicker.isExhausted(at) == true)
        #expect(AccountPicker.isExhausted(lower, policy: LimitPolicy(threshold: 80)) == true)
        #expect(AccountPicker.isExhausted(nil) == false)
    }

    @Test func nobodyWithRoomMeansNobody() {
        #expect(best(["a": .init(five: 100), "b": .init(five: 10, seven: 99)]) == nil)
        #expect(best([:], among: [account("a")]) == nil)
    }

    @Test func resetWindowIsEmpty() {
        #expect(best(["a": .init(five: 100, resetsIn: -1), "b": .init(five: 10)]) == "a")
    }

    @Test func accountWithoutA5HourWindowIsNotSkipped() {
        #expect(best(["a": .init(five: nil, seven: 10), "b": .init(five: 50, seven: 10)]) == "a")
    }

    @Test func skipsCurrentItsTwinAndLoggedOut() {
        let accounts = [account("a", email: "me@example.com"), account("b", email: "ME@example.com"), account("c", loggedIn: false), account("d")]
        let usage: [String: UsageSnapshot] = ["a": .init(five: 0), "b": .init(five: 0), "c": .init(five: 0), "d": .init(five: 90)]
        #expect(best(usage, among: accounts, otherThan: accounts[0]) == "d")
    }
}

struct UsageCacheTests {
    let home: TestHome
    let cache: UsageCacheFile
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        home = try TestHome()
        cache = UsageCacheFile(url: home.url.appendingPathComponent("cache/usage.json"))
    }

    @Test func olderReadingDoesNotReplaceANewerOne() {
        cache.merge(["a": .init(five: 50, fetchedAt: start)])
        cache.merge(["a": .init(five: 10, fetchedAt: start - 60), "b": .init(five: 1, fetchedAt: start)])
        #expect(cache.load()["a"]?.fiveHour?.utilization == 50)
        #expect(cache.load()["b"] != nil)
    }

    @Test func staleSaveKeepsOtherAccounts() {
        cache.merge(["a": .init(five: 50, fetchedAt: start)])
        cache.merge(["b": .init(five: 10, fetchedAt: start)])
        #expect(cache.load().count == 2)
        cache.drop("a")
        #expect(cache.load().keys.sorted() == ["b"])
    }

    @Test func parallelWritersLoseNothing() async {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<40 {
                group.addTask { [cache, start] in cache.merge(["s\(index)": .init(five: 1, fetchedAt: start)]) }
            }
        }
        #expect(cache.load().count == 40)
    }

    // MARK: Refresher

    private actor Calls {
        var count = 0
        func add() { count += 1 }
    }

    private func seat(_ slug: String) -> Seat { Seat(slug: slug, configDir: home.url.appendingPathComponent(slug)) }

    @Test func backsOffPerAccountEvenWhenForced() async {
        let calls = Calls()
        let refresher = UsageRefresher(fetch: { seat, cached, _ in
            await calls.add()
            return seat.slug == "a" ? (cached, .rateLimited(retryAt: nil)) : (.init(five: 1), nil)
        }, cache: cache, email: { _ in nil })
        _ = await refresher.refresh([seat("a"), seat("b")], force: true)
        let second = await refresher.refresh([seat("a"), seat("b")], force: true)
        #expect(await calls.count == 3)
        #expect(second["a"]?.problem == .rateLimited(retryAt: nil))
        #expect(second["b"]?.problem == nil)
    }

    @Test func triesAgainAfterTheBackOff() async {
        let clock = Clock()
        let calls = Calls()
        let refresher = UsageRefresher(fetch: { _, _, _ in
            await calls.add()
            return (nil, .network("offline"))
        }, cache: cache, email: { _ in nil }, now: { clock.now })
        _ = await refresher.refresh([seat("a")])
        clock.advance(61)
        _ = await refresher.refresh([seat("a")])
        clock.advance(61)
        _ = await refresher.refresh([seat("a")])
        #expect(await calls.count == 2)
    }

    @Test func simultaneousRefreshesShareARequest() async {
        let calls = Calls()
        let refresher = UsageRefresher(fetch: { _, _, _ in
            await calls.add()
            try? await Task.sleep(for: .milliseconds(50))
            return (.init(five: 1), nil)
        }, cache: cache)
        let seats = [seat("a")]
        async let first = refresher.refresh(seats)
        async let second = refresher.refresh(seats)
        #expect(await first["a"]?.snapshot != nil)
        #expect(await second["a"]?.snapshot != nil)
        #expect(await calls.count == 1)
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }
}

struct SettingsTests {
    let home: TestHome
    let settings: SettingsStore

    init() throws {
        home = try TestHome()
        settings = SettingsStore(seats: home.store)
    }

    @Test func remembersChanges() throws {
        #expect(!settings.exists)
        #expect(settings.load() == CSwapSettings())
        try settings.update { $0.limits.model = "Fable" }
        try settings.update { $0.switchesAtLimit = false }
        #expect(settings.exists)
        #expect(settings.load().limits == LimitPolicy(threshold: 99, model: "Fable"))
        #expect(!settings.load().switchesAtLimit)
    }

    @Test func unknownAndMissingKeysKeepTheRest() throws {
        try home.write(#"{"switchesAtLimit": false, "later": 1}"#, to: ".cswap/.settings.json")
        #expect(!settings.load().switchesAtLimit)
        #expect(settings.load().limits == LimitPolicy())
    }

    @Test func damagedFileIsNotReplaced() throws {
        try home.write("{", to: ".cswap/.settings.json")
        #expect(throws: SafeFile.Unreadable.self) { try settings.update { $0.switchesAtLimit = false } }
        #expect(try home.text(".cswap/.settings.json") == "{")
    }
}
