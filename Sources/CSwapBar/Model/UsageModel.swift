import CSwapKit
import Foundation
import Observation

/// Fetches the limits of all accounts. Freshness, the shared cache and
/// back-off are UsageRefresher's.
@MainActor
@Observable
final class UsageModel {
    private(set) var isRefreshing = false

    @ObservationIgnored private let accounts: AccountsModel
    @ObservationIgnored private let refresher = UsageRefresher()

    init(accounts: AccountsModel) {
        self.accounts = accounts
    }

    func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let readings = await refresher.refresh(accounts.accounts.map(\.seat), force: force)
        for item in accounts.items {
            guard let reading = readings[item.id] else { continue }
            if item.usage != reading.snapshot { item.usage = reading.snapshot }
            if item.problem != reading.problem { item.problem = reading.problem }
        }
    }

    /// Picks up usage `cswap` fetched, when it is newer than ours.
    func mergeCache() async {
        let cache = await offMain { UsageCache.load() }
        for item in accounts.items {
            guard let snapshot = cache[item.id], snapshot.belongs(to: item.account.email),
                  (item.usage?.fetchedAt ?? .distantPast) < snapshot.fetchedAt else { continue }
            item.usage = snapshot
            item.problem = nil
        }
    }
}
