import Foundation

public struct UsageReading: Sendable {
    public var snapshot: UsageSnapshot?
    public var problem: UsageProblem?
}

/// Fetches usage for many accounts, serves fresh values from the shared cache
/// and backs off per account. One instance per process.
public actor UsageRefresher {
    typealias Fetch = @Sendable (_ seat: Seat, _ cached: UsageSnapshot?, _ force: Bool) async -> (UsageSnapshot?, UsageProblem?)

    private struct Backoff {
        var until: Date
        var failures: Int
        var problem: UsageProblem
    }

    /// Each fetch starts `security` first; 100 of those at once stall a Mac.
    private static let parallelFetches = 8

    private let fetch: Fetch
    private let cache: UsageCacheFile
    private let email: @Sendable (Seat) -> String?
    private let now: @Sendable () -> Date
    private var backoffs: [String: Backoff] = [:]
    private var running: [String: Task<UsageReading, Never>] = [:]

    public init() {
        let fetcher = SeatUsageFetcher()
        self.init(fetch: { await fetcher.fetch($0, cached: $1, force: $2) }, cache: UsageCache.file)
    }

    init(
        fetch: @escaping Fetch, cache: UsageCacheFile,
        email: @escaping @Sendable (Seat) -> String? = { SeatStore().profile(of: $0)?.email },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.email = email
        self.fetch = fetch
        self.cache = cache
        self.now = now
    }

    /// Reads and saves the shared cache. `force` skips the freshness check,
    /// never a back-off.
    public func refresh(_ seats: [Seat], force: Bool = false) async -> [String: UsageReading] {
        let known = cache.load()
        var readings: [String: UsageReading] = [:]
        await withTaskGroup(of: (String, UsageReading).self) { group in
            var waiting = seats.makeIterator()
            func startNext() {
                guard let seat = waiting.next() else { return }
                group.addTask { (seat.slug, await self.reading(of: seat, cached: known[seat.slug], force: force)) }
            }
            for _ in 0..<Self.parallelFetches { startNext() }
            for await (slug, reading) in group {
                readings[slug] = reading
                startNext()
            }
        }
        cache.merge(readings.compactMapValues(\.snapshot))
        return readings
    }

    /// Two refreshes at once share one request per account.
    private func reading(of seat: Seat, cached: UsageSnapshot?, force: Bool) async -> UsageReading {
        if let task = running[seat.slug] { return await task.value }
        if let backoff = backoffs[seat.slug], backoff.until > now() {
            // Someone else may have logged in here since.
            return UsageReading(snapshot: cached?.belongs(to: email(seat)) == true ? cached : nil, problem: backoff.problem)
        }
        let task = Task { [fetch] in
            let (snapshot, problem) = await fetch(seat, cached, force)
            return UsageReading(snapshot: snapshot, problem: problem)
        }
        running[seat.slug] = task
        let reading = await task.value
        running[seat.slug] = nil
        backOff(seat.slug, after: reading.problem)
        return reading
    }

    private func backOff(_ slug: String, after problem: UsageProblem?) {
        guard let problem else {
            backoffs[slug] = nil
            return
        }
        let failures = (backoffs[slug]?.failures ?? 0) + 1
        let delay: TimeInterval
        switch problem {
        case .notLoggedIn, .idle:
            // Cheap local checks; look again next time.
            backoffs[slug] = nil
            return
        case let .rateLimited(retryAt):
            // Without a usable Retry-After hold off for 5 minutes: the hourly
            // budget is already gone.
            delay = min(max(retryAt?.timeIntervalSince(now()) ?? 0, 300), 900)
        case .unauthorized:
            // Short, so a new login shows its numbers soon.
            delay = 60
        case .network:
            delay = min(60 * pow(2, Double(failures - 1)), 600)
        }
        backoffs[slug] = Backoff(until: now().addingTimeInterval(delay), failures: failures, problem: problem)
    }
}
