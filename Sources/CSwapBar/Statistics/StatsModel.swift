import CSwapKit
import Foundation
import Observation

@MainActor
@Observable
final class StatsModel {
    static let shared = StatsModel()

    /// Everything the window shows for one selection and range.
    struct Page: Sendable {
        var report: StatsReport
        var figures: StatsFigures
    }

    enum Phase { case opening, firstScan, empty, ready }

    private(set) var page: Page?
    private(set) var palette = StatsPalette()
    private(set) var removedSeats: Set<String> = []
    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false
    /// Without a price list no cost is shown at all.
    private(set) var hasPrices = false
    private(set) var phase = Phase.opening

    var selection = StatsSelection.all { didSet { if selection != oldValue { recompute() } } }
    var range = StatsRange.month { didSet { if range != oldValue { recompute() } } }
    var metric = StatsMetric.fresh

    @ObservationIgnored private var snapshot: StatsSnapshot?
    @ObservationIgnored private var prices = PriceBook.empty
    @ObservationIgnored private let store: StatsStore
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var computing: Task<Void, Never>?

    init(seats: SeatStore = SeatStore()) {
        store = StatsStore(seats: seats)
    }

    /// Shows the last saved figures at once, then reads new transcript lines
    /// every minute while the window is open.
    func start() {
        following?.cancel()
        following = Task { [weak self] in
            if let self, snapshot == nil {
                let (cached, prices) = await offMain { [store] in (store.cached(), PriceStore(stats: store).cached()) }
                show(cached, prices: prices)
            }
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// A scan that already runs goes on, so closing the window during the
    /// first one loses nothing.
    func stop() {
        following?.cancel()
        following = nil
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        if snapshot == nil { phase = .firstScan }
        Task {
            async let loadedPrices = PriceStore(stats: store).load()
            let fresh = await offMain { [store] in store.refresh() }
            await show(fresh, prices: loadedPrices)
            isRefreshing = false
        }
    }

    func isRemoved(_ bucket: StatsBucket) -> Bool {
        bucket.seatSlug.map(removedSeats.contains) ?? false
    }

    private func show(_ snapshot: StatsSnapshot?, prices: PriceBook) {
        self.prices = prices
        hasPrices = !prices.isEmpty
        guard let snapshot else { return }
        self.snapshot = snapshot
        removedSeats = snapshot.removedSeats
        updatedAt = snapshot.updatedAt
        if case let .bucket(bucket) = selection, !snapshot.buckets.contains(bucket) { selection = .all }
        recompute()
    }

    /// Years of history take a moment to add up, so that runs in the
    /// background and only the latest request is shown.
    private func recompute() {
        guard let snapshot else { return }
        guard !snapshot.isEmpty else { phase = .empty; return }
        let (selection, range, prices) = (selection, range, prices)
        computing?.cancel()
        computing = Task {
            let (page, palette) = await offMain { () -> (Page, StatsPalette) in
                let palette = StatsPalette(snapshot: snapshot)
                let report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices)
                return (Page(report: report, figures: StatsFigures(snapshot: snapshot, report: report, palette: palette)), palette)
            }
            guard !Task.isCancelled else { return }
            self.palette = palette
            self.page = page
            phase = .ready
        }
    }
}
