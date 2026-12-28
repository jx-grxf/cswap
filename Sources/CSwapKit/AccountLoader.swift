import Foundation

/// What a load reads again. Requests made while a load runs are merged into
/// the next one.
public struct AccountLoadRequest: Sendable {
    /// Every seat, the default seat and the shell integration.
    public var everything = false
    /// Login and profile of these seats.
    public var seats: Set<String> = []
    /// Running sessions of every seat.
    public var sessions = false
    /// Claude Desktop profiles.
    public var desktop = false

    public init(everything: Bool = false, seats: Set<String> = [], sessions: Bool = false, desktop: Bool = false) {
        self.everything = everything
        self.seats = seats
        self.sessions = sessions
        self.desktop = desktop
    }

    public var isEmpty: Bool { !everything && seats.isEmpty && !sessions && !desktop }

    public mutating func merge(_ other: AccountLoadRequest) {
        everything = everything || other.everything
        seats.formUnion(other.seats)
        sessions = sessions || other.sessions
        desktop = desktop || other.desktop
    }
}

public struct AccountLoadResult: Sendable {
    public var seats: [Account]
    /// Only read by a full load.
    public var defaultSlug: String?
    public var preferredSlug: String?
    public var isShellIntegrationInstalled: Bool?
}

/// Reads what the menu shows from disk and the Keychain. Each seat costs a
/// full parse of its `.claude.json`, which grows to several hundred KB, and
/// a `security` run, so this runs off the main thread and reads seats in
/// parallel.
public struct AccountLoader: Sendable {
    public let store: SeatStore
    public let reader: SeatCredentialReader
    public let desktopStore: DesktopProfileStore

    public init(store: SeatStore = SeatStore()) {
        self.store = store
        reader = SeatCredentialReader()
        desktopStore = DesktopProfileStore(seats: store)
    }

    public func load(_ request: AccountLoadRequest, current: [Account] = []) -> AccountLoadResult {
        guard !request.everything, request.seats.isSubset(of: Set(current.map(\.id))) else {
            return loadEverything()
        }
        var seats = current
        let changed = seats.indices.filter { request.seats.contains(seats[$0].id) }
        for (index, info) in zip(changed, concurrentMap(changed.map { seats[$0].seat }, info(for:))) {
            seats[index] = info
        }
        if request.sessions {
            let sessions = concurrentMap(seats.map(\.seat), store.runningSessions(of:))
            for index in seats.indices { seats[index].sessions = sessions[index] }
        }
        if request.desktop || !changed.isEmpty {
            assignDesktop(&seats)
        }
        return AccountLoadResult(seats: seats)
    }

    private func loadEverything() -> AccountLoadResult {
        var seats = concurrentMap(store.seats(), info(for:))
        assignDesktop(&seats)
        return AccountLoadResult(
            seats: seats,
            defaultSlug: store.defaultSeat().slug,
            preferredSlug: store.preferredSeat().slug,
            isShellIntegrationInstalled: ShellIntegration(store: store).isInstalled
        )
    }

    private func info(for seat: Seat) -> Account {
        let profile = store.profile(of: seat)
        let credentials = reader.credentials(for: seat)
        return Account(
            seat: seat,
            // A profile without a stored login is a leftover from an
            // unfinished login; don't present it as this seat's account.
            email: credentials == nil ? nil : profile?.email,
            organizationName: credentials == nil ? nil : profile?.organizationName,
            planLabel: credentials?.planLabel,
            isLoggedIn: credentials != nil && profile != nil,
            accountUUID: profile?.accountUUID,
            sessions: store.runningSessions(of: seat)
        )
    }

    private func assignDesktop(_ seats: inout [Account]) {
        let assigned = desktopStore.assign(
            desktopStore.profiles(), toAccounts: seats.map { (slug: $0.id, accountUUID: $0.accountUUID) }
        )
        for index in seats.indices {
            let profile = DesktopProfileStore.preferred(assigned[seats[index].id] ?? [])
            let ownUUID = seats[index].accountUUID
            seats[index].desktop = profile
            seats[index].desktopHasForeignLogin =
                profile.map { $0.isLoggedIn && $0.accountUUID != nil && $0.accountUUID != ownUUID } ?? false
        }
    }

    /// `map` with the calls spread over all cores: each one mostly waits on
    /// the disk or a `security` subprocess.
    private func concurrentMap<T>(_ seats: [Seat], _ transform: (Seat) -> T) -> [T] {
        var results = [T?](repeating: nil, count: seats.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let slots = buffer
            DispatchQueue.concurrentPerform(iterations: seats.count) { index in
                slots[index] = transform(seats[index])
            }
        }
        return results.compactMap { $0 }
    }
}
