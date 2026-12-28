import CSwapKit
import Foundation
import Observation

/// The accounts on this Mac and which one new sessions use. Reads run off
/// the main thread, one at a time.
@MainActor
@Observable
final class AccountsModel {
    private(set) var items: [AccountItem] = []
    /// The account plain `claude` starts right now.
    private(set) var activeID = Seat.mainSlug
    /// The account the user picked; differs from `activeID` only while new
    /// sessions avoid it because it is at its limit.
    private(set) var preferredID = Seat.mainSlug
    private(set) var isSetUp = true
    private(set) var isDesktopInstalled = false
    private(set) var hasLoaded = false
    /// Account id to another account with the same claude.ai login.
    private(set) var duplicates: [String: String] = [:]

    let seats: SeatStore

    @ObservationIgnored private var pending = AccountLoadRequest()
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Counts the app's own changes. A load that started before one of them
    /// may have read the old state; it is dropped and run again.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var savedUsage: [String: UsageSnapshot] = [:]

    init(seats: SeatStore) {
        self.seats = seats
    }

    var active: AccountItem? { item(activeID) }
    var preferred: AccountItem? { item(preferredID) }
    var others: [AccountItem] { items.filter { $0.id != activeID } }
    var accounts: [Account] { items.map(\.account) }
    var isAvoidingDefault: Bool { activeID != preferredID && preferred != nil }

    func item(_ id: String) -> AccountItem? {
        items.first { $0.id == id }
    }

    /// Every account's numbers in the form AccountPicker takes.
    var usage: [String: UsageSnapshot] {
        items.reduce(into: [:]) { $0[$1.id] = $1.usage }
    }

    // MARK: - Loading

    /// A request made while a load runs is merged into the next one. Returns
    /// once the queue is empty, so the request is in `items` by then.
    func load(_ request: AccountLoadRequest = AccountLoadRequest(everything: true)) async {
        pending.merge(request)
        if loading == nil {
            loading = Task { [weak self] in await self?.runLoads() }
        }
        await loading?.value
    }

    private func runLoads() async {
        let loader = AccountLoader(store: seats)
        while !pending.isEmpty {
            let request = pending
            pending = AccountLoadRequest()
            let current = accounts
            let before = edits
            let isFirst = !hasLoaded
            let (result, usage, desktop) = await offMain {
                (
                    loader.load(request, current: current),
                    isFirst ? UsageCache.load() : nil,
                    request.everything || request.desktop ? loader.desktopStore.appURL != nil : nil
                )
            }
            if let usage { savedUsage = usage }
            if let desktop, desktop != isDesktopInstalled { isDesktopInstalled = desktop }
            if before == edits {
                show(result)
            } else {
                pending.merge(AccountLoadRequest(everything: true))
            }
        }
        loading = nil
    }

    private func show(_ result: AccountLoadResult) {
        let known = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let updated = result.seats.map { account -> AccountItem in
            guard let item = known[account.id] else {
                return AccountItem(account, usage: savedUsage[account.id])
            }
            if item.account != account { item.account = account }
            return item
        }
        for item in updated {
            // Numbers saved for another login of the same account are wrong now.
            if item.usage?.belongs(to: item.account.email) == false { item.usage = nil }
            // A login that came or went outdates what the last fetch said.
            if item.account.isLoggedIn, item.problem == .notLoggedIn { item.problem = nil }
        }
        if updated.map(\.id) != items.map(\.id) { items = updated }
        if let id = result.defaultSlug, id != activeID { activeID = id }
        if let id = result.preferredSlug, id != preferredID { preferredID = id }
        if let installed = result.isShellIntegrationInstalled, installed != isSetUp { isSetUp = installed }
        updateDuplicates()
        if !hasLoaded { hasLoaded = true }
    }

    /// One pass for the whole list; the menu asks for it in every row.
    private func updateDuplicates() {
        var byEmail: [String: [String]] = [:]
        for account in accounts {
            guard let email = account.email else { continue }
            byEmail[email.lowercased(), default: []].append(account.id)
        }
        var result: [String: String] = [:]
        for group in byEmail.values where group.count > 1 {
            for id in group { result[id] = group.first { $0 != id } }
        }
        if result != duplicates { duplicates = result }
    }

    // MARK: - Changes

    /// The user's own choice of default.
    func setDefault(_ account: Account) async throws {
        try await offMain { [seats] in try seats.setDefault(account.seat) }
        edits += 1
        activeID = account.id
        preferredID = account.id
    }

    /// Sends new sessions elsewhere and keeps the user's choice.
    func setTemporaryDefault(_ account: Account) async throws {
        let preferred = try await offMain { [seats] in
            try seats.setTemporaryDefault(account.seat)
            return seats.preferredSeat().slug
        }
        edits += 1
        activeID = account.id
        preferredID = preferred
    }

    func create(_ slug: String) async throws -> AccountItem {
        let seat = try await offMain { [seats] in try seats.create(slug: slug) }
        edits += 1
        // Listed at once as not logged in; the load fills it in.
        let item = AccountItem(Account(seat: seat, isLoggedIn: false))
        if let existing = self.item(slug) { return existing }
        let index = items.firstIndex { !$0.account.seat.isMain && $0.id > slug } ?? items.endIndex
        items.insert(item, at: index)
        Task { await load() }
        return item
    }

    func remove(_ account: Account) async throws {
        let (active, preferred) = try await offMain { [seats] in
            try seats.remove(account.seat)
            var usage = UsageCache.load()
            usage[account.id] = nil
            UsageCache.save(usage)
            return (seats.defaultSeat().slug, seats.preferredSeat().slug)
        }
        edits += 1
        savedUsage[account.id] = nil
        items.removeAll { $0.id == account.id }
        activeID = active
        preferredID = preferred
        updateDuplicates()
        Task { await load() }
    }
}
