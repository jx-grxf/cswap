import CSwapKit
import Foundation

struct DashboardStart {
    var tab = DashboardState.Tab.accounts
    var statsAccount: String?
    var statsRange = StatsRange.all
}

/// Everything the dashboard shows. Drawing only reads it; `Dashboard` changes it.
struct DashboardState {
    enum Tab: Int, CaseIterable {
        case accounts, sessions, stats, settings

        var title: String {
            switch self {
            case .accounts: return "Accounts"
            case .sessions: return "Sessions"
            case .stats: return "Stats"
            case .settings: return "Settings"
            }
        }
    }

    struct Message: Equatable {
        var text: String
        var symbol: String
        var style: TextStyle
        var until: Date
    }

    var tab = Tab.accounts
    var folder = ""

    var accounts: [Account] = []
    var isLoaded = false
    var activeSlug: String?
    var preferredSlug: String?
    var usage: [String: UsageSnapshot] = [:]
    var problems: [String: UsageProblem] = [:]
    var isCheckingLimits = false

    var settings = CSwapSettings()
    var bindings: [FolderBinding] = []
    var limitEvents: [LimitEvent] = []
    var isLimitHookInstalled = false
    var checks: [SetupCheck] = []

    var stats = StatsState()

    var selectedAccount: String?
    var selectedSession: String?
    var selectedSetting = SettingRow.switchAtLimit
    var filter = TextField()
    var isFiltering = false

    var dialog: Dialog?
    var message: Message?
    /// What a background action is doing; no second one starts meanwhile.
    var activity: String?
}

struct StatsState {
    enum Page: Int, CaseIterable {
        case overview, daily, models, accounts

        var title: String {
            switch self {
            case .overview: return "Overview"
            case .daily: return "Daily"
            case .models: return "Models"
            case .accounts: return "Accounts"
            }
        }
    }

    var snapshot: StatsSnapshot?
    var figures: StatsFigures?
    var isReading = false
    var selection = StatsSelection.all
    var range = StatsRange.all
    var page = Page.overview
    var scroll = 0

    var selections: [StatsSelection] {
        guard let snapshot else { return [.all] }
        let used = Set(snapshot.rows.map(\.bucket))
        return [.all] + snapshot.buckets.filter { $0.seatSlug != nil || used.contains($0) }.map(StatsSelection.bucket)
    }
}

/// A running session, or one that stopped at a limit.
struct SessionRow: Identifiable, Equatable {
    var session: RunningSession
    var limit: LimitEvent?

    var id: String { "\(session.pid) \(session.sessionId)" }
    var title: String { TextWidth.printable(session.title) }
}

enum SettingRow: Hashable {
    case switchAtLimit, threshold, model, limitHook
    case folder(String)
    case addFolder
    case check(String)
}

extension DashboardState {
    var policy: LimitPolicy { settings.limits }

    private func matches(_ values: [String?]) -> Bool {
        filter.text.isEmpty || values.contains { $0?.localizedCaseInsensitiveContains(filter.text) == true }
    }

    var visibleAccounts: [Account] {
        accounts.filter { matches([$0.id, $0.email, $0.organizationName]) }
    }

    /// Stopped sessions first, then by account, newest first.
    var sessionRows: [SessionRow] {
        let events = Dictionary(limitEvents.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = accounts.flatMap(\.sessions).map { SessionRow(session: $0, limit: events[$0.sessionId]) }
        return (rows.filter { $0.limit != nil } + rows.filter { $0.limit == nil })
            .filter { matches([$0.title, $0.session.seatSlug, $0.session.cwd]) }
    }

    var settingRows: [SettingRow] {
        [.switchAtLimit, .threshold, .model, .limitHook] + bindings.map { .folder($0.path) } + [.addFolder]
            + checks.map { .check($0.name) }
    }

    var currentAccount: Account? {
        let visible = visibleAccounts
        return visible.first { $0.id == selectedAccount } ?? visible.first
    }

    var currentSession: SessionRow? {
        let rows = sessionRows
        return rows.first { $0.id == selectedSession } ?? rows.first
    }

    func account(_ slug: String) -> Account? { accounts.first { $0.id == slug } }

    // MARK: - Limits

    struct FullLimit {
        var name: String
        var percent: Int
        var resetsAt: Date?
    }

    struct Limit {
        var name: String
        var label: String
        var window: UsageWindow
        /// Decides whether the account is full; a model's limit only does
        /// when that model matters.
        var counts = true
    }

    func limits(of account: Account) -> [Limit] {
        guard account.isLoggedIn, let usage = usage[account.id] else { return [] }
        return [
            usage.fiveHour.map { Limit(name: "5-hour limit", label: "5 hours", window: $0) },
            usage.sevenDay.map { Limit(name: "weekly limit", label: "7 days", window: $0) },
        ].compactMap { $0 } + usage.scoped.map { scoped in
            let name = TextWidth.printable(scoped.name)
            return Limit(
                name: "weekly \(name) limit", label: name, window: scoped.window,
                counts: policy.model?.caseInsensitiveCompare(scoped.name) == .orderedSame
            )
        }
    }

    /// The limit that keeps the account closed longest, when it is full.
    func fullLimit(of account: Account) -> FullLimit? {
        guard AccountPicker.isExhausted(usage[account.id], policy: policy) else { return nil }
        return limits(of: account)
            .filter { $0.counts && $0.window.currentUtilization >= policy.threshold }
            .max { ($0.window.resetsAt ?? .distantPast) < ($1.window.resetsAt ?? .distantPast) }
            .map { FullLimit(name: $0.name, percent: Int($0.window.currentUtilization.rounded()), resetsAt: $0.window.resetsAt) }
    }

    func room(of account: Account) -> Double? {
        account.isLoggedIn ? AccountPicker.headroom(usage[account.id], policy: policy) : nil
    }

    func bestAccount(otherThan current: Account? = nil) -> Account? {
        AccountPicker.best(among: accounts, usage: usage, otherThan: current, policy: policy)
    }

    /// Where a session of `source` can go, most room first.
    func moveTargets(from source: Account?) -> [Account] {
        accounts
            .filter { $0.isLoggedIn && $0.id != source?.id && !(source?.sharesLogin(with: $0) ?? false) }
            .sorted { (room(of: $0) ?? -1, $1.id) > (room(of: $1) ?? -1, $0.id) }
    }

    var accountsSharingLogin: Set<String> {
        let byLogin = Dictionary(grouping: accounts.filter { $0.isLoggedIn && $0.email != nil }) { $0.email?.lowercased() }
        return Set(byLogin.values.filter { $0.count > 1 }.joined().map(\.id))
    }

    func sharedLogins(of account: Account) -> [Account] {
        guard account.isLoggedIn else { return [] }
        return accounts.filter { $0.isLoggedIn && $0.id != account.id && $0.sharesLogin(with: account) }
    }
}

enum ShortTime {
    /// `36m`, `3h 54m`, `2d 7h`.
    static func remaining(until date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let seconds = Int(date.timeIntervalSince(now))
        guard seconds > 0 else { return "now" }
        let (days, hours, minutes) = (seconds / 86400, seconds % 86400 / 3600, seconds % 3600 / 60)
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return minutes == 0 ? "<1m" : "\(minutes)m"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let minutes = Int(now.timeIntervalSince(date)) / 60
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 48 * 60 { return "\(minutes / 60)h ago" }
        return "\(minutes / 1440)d ago"
    }
}
