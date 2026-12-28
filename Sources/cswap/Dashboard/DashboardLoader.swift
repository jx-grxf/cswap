import CSwapKit
import Foundation

/// What the dashboard reads while it is open. A look every few seconds has to
/// cost next to nothing, so everything but the session records is read only
/// after its file changed.
struct DashboardLoader: Sendable {
    /// Files in the root that decide what new sessions use.
    struct Setup: Sendable {
        var slugs: [String]
        var activeSlug: String
        var preferredSlug: String
        var settings: CSwapSettings
        var bindings: [FolderBinding]
    }

    struct Change: Sendable {
        var sessions: [String: [RunningSession]] = [:]
        var limitEvents: [LimitEvent] = []
        var setup: Setup?
        var usage: [String: UsageSnapshot]?
        /// Accounts without a login whose `.claude.json` was written since.
        var loggedIn: Set<String> = []
    }

    /// Modification times seen by the last look.
    struct Marks: Sendable {
        var root: Date?
        var usage: Date?
        var profiles: [String: Date] = [:]
    }

    let store: SeatStore

    func look(at accounts: [Account], since marks: Marks) -> (Change, Marks) {
        var change = Change()
        var marks = marks
        for account in accounts { change.sessions[account.id] = store.runningSessions(of: account.seat) }
        change.limitEvents = LimitEventStore(seats: store).pending()

        // Every file in the root is replaced on a write, which changes the folder.
        let root = modified(store.root)
        if root != marks.root {
            marks.root = root
            change.setup = setup()
        }
        let usage = modified(UsageCache.url)
        if usage != marks.usage {
            marks.usage = usage
            change.usage = UsageCache.load()
        }
        for account in accounts where !account.isLoggedIn {
            guard let date = modified(account.seat.claudeJSONURL) else { continue }
            if let known = marks.profiles[account.id], known != date { change.loggedIn.insert(account.id) }
            marks.profiles[account.id] = date
        }
        return (change, marks)
    }

    func setup() -> Setup {
        Setup(
            slugs: store.seats().map(\.slug), activeSlug: store.defaultSeat().slug, preferredSlug: store.preferredSeat().slug,
            settings: SettingsStore(seats: store).load(), bindings: FolderBindingStore(seats: store).all()
        )
    }

    private func modified(_ url: URL) -> Date? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
}

/// Results of background work, handed to the thread that draws.
final class Mailbox<Receiver>: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [(Receiver) -> Void] = []
    private let wake: () -> Void

    init(wake: @escaping () -> Void) { self.wake = wake }

    func post(_ message: @escaping (Receiver) -> Void) {
        lock.lock()
        messages.append(message)
        lock.unlock()
        wake()
    }

    func take() -> [(Receiver) -> Void] {
        lock.lock()
        defer { lock.unlock() }
        let taken = messages
        messages = []
        return taken
    }
}
