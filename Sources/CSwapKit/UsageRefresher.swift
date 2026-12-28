import Foundation

public struct UsageReading: Sendable {
    public var snapshot: UsageSnapshot?
    public var problem: UsageProblem?
}

/// Fetches usage for many accounts, serves fresh values from the shared cache
/// and backs off per account. One instance per process.
public actor UsageRefresher {
    private let fetcher = SeatUsageFetcher()

    public init() {}

    /// Reads and saves the shared cache. `force` skips the freshness check,
    /// never a back-off.
    public func refresh(_ seats: [Seat], force: Bool = false) async -> [String: UsageReading] {
        let cache = UsageCache.load()
        let readings = await withTaskGroup(of: (String, UsageReading).self) { group in
            for seat in seats {
                group.addTask { [fetcher] in
                    let (snapshot, problem) = await fetcher.fetch(seat, cached: cache[seat.slug], force: force)
                    return (seat.slug, UsageReading(snapshot: snapshot, problem: problem))
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        UsageCache.save(cache.merging(readings.compactMapValues(\.snapshot)) { _, new in new })
        return readings
    }
}
