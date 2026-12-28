import CSwapKit
import Foundation

/// What a load reads again. Requests made while a load runs are merged into
/// the next one.
struct SeatLoadRequest: Sendable {
    /// Every seat, the default seat and the shell integration.
    var everything = false
    /// Login and profile of these seats.
    var seats: Set<String> = []
    /// Running sessions of every seat.
    var sessions = false
    /// Claude Desktop profiles.
    var desktop = false

    var isEmpty: Bool { !everything && seats.isEmpty && !sessions && !desktop }

    mutating func merge(_ other: SeatLoadRequest) {
        everything = everything || other.everything
        seats.formUnion(other.seats)
        sessions = sessions || other.sessions
        desktop = desktop || other.desktop
    }
}

struct SeatLoadResult: Sendable {
    var seats: [SeatInfo]
    /// Only read by a full load.
    var defaultSlug: String?
    var preferredSlug: String?
    var isShellIntegrationInstalled: Bool?
}

/// Reads what the menu shows from disk and the Keychain. Each seat costs a
/// full parse of its `.claude.json`, which grows to several hundred KB, and
/// a `security` run, so this runs off the main thread and reads seats in
/// parallel.
struct SeatLoader: Sendable {
    let store: SeatStore
    let reader: SeatCredentialReader
    let desktopStore: DesktopProfileStore

    func load(_ request: SeatLoadRequest, current: [SeatInfo]) -> SeatLoadResult {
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
        return SeatLoadResult(seats: seats)
    }

    private func loadEverything() -> SeatLoadResult {
        var seats = concurrentMap(store.seats(), info(for:))
        assignDesktop(&seats)
        return SeatLoadResult(
            seats: seats,
            defaultSlug: store.defaultSeat().slug,
            preferredSlug: store.preferredSeat().slug,
            isShellIntegrationInstalled: ShellIntegration(store: store).isInstalled
        )
    }

    private func info(for seat: Seat) -> SeatInfo {
        let profile = store.profile(of: seat)
        let credentials = reader.credentials(for: seat)
        return SeatInfo(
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

    private func assignDesktop(_ seats: inout [SeatInfo]) {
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
