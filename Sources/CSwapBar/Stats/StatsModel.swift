import CSwapKit
import Foundation
import Observation

@MainActor
@Observable
final class StatsModel {
    static let shared = StatsModel()

    private(set) var snapshot: StatsSnapshot?
    private(set) var prices = PriceBook.empty
    private(set) var report: StatsReport?
    private(set) var isRefreshing = false
    private(set) var emails: [String: String] = [:]

    var selection = StatsSelection.all {
        didSet { recompute() }
    }

    var range = StatsRange.all {
        didSet { recompute() }
    }

    private let seats = SeatStore()
    private let store: StatsStore
    private var autoRefresh: Task<Void, Never>?

    private init() {
        store = StatsStore(seats: seats)
    }

    var buckets: [StatsBucket] { snapshot?.buckets ?? [] }

    /// Shows the last saved figures right away, then reads new transcript
    /// lines in the background.
    func start() {
        if snapshot == nil {
            snapshot = store.cached()
            prices = PriceStore(stats: store).cached()
            recompute()
        }
        refresh()
        autoRefresh?.cancel()
        autoRefresh = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.refresh()
            }
        }
    }

    func stop() {
        autoRefresh?.cancel()
        autoRefresh = nil
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let store = store
        let seats = seats
        Task {
            async let fetchedPrices = PriceStore(stats: store).load()
            let fresh = await Task.detached(priority: .userInitiated) { store.refresh() }.value
            let emails = await Task.detached {
                Dictionary(uniqueKeysWithValues: seats.seats().compactMap { seat in
                    seats.profile(of: seat).map { (seat.slug, $0.email) }
                })
            }.value
            prices = await fetchedPrices
            snapshot = fresh
            self.emails = emails
            if case let .bucket(bucket) = selection, !fresh.buckets.contains(bucket) {
                selection = .all
            }
            recompute()
            isRefreshing = false
        }
    }

    func isRemoved(_ bucket: StatsBucket) -> Bool {
        bucket.seatSlug.map { snapshot?.removedSeats.contains($0) ?? false } ?? false
    }

    private func recompute() {
        guard let snapshot else {
            report = nil
            return
        }
        report = StatsReport(snapshot: snapshot, selection: selection, range: range, prices: prices)
    }
}
