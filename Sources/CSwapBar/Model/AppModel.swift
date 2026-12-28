import AppKit
import CSwapKit
import Observation

/// Ties the parts together: what happens after a change on disk, a new
/// reading or a click. Views read the parts, so each redraws for its own
/// part only.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let preferences: Preferences
    let notices = Notices()
    let clock = MinuteClock()
    let accounts: AccountsModel
    let usage: UsageModel
    let limits: LimitsModel
    let folders: FoldersModel
    let seats: SeatStore

    /// Session ids being moved right now.
    var moving: Set<String> = []
    var isSettingUp = false

    @ObservationIgnored let notifier = LimitNotifier()
    @ObservationIgnored private var watcher: SeatWatcher?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var desktopObservers: [NSObjectProtocol] = []

    init(seats: SeatStore = SeatStore(), defaults: UserDefaults = .standard) {
        self.seats = seats
        preferences = Preferences(defaults: defaults)
        accounts = AccountsModel(seats: seats)
        usage = UsageModel(accounts: accounts)
        limits = LimitsModel(seats: seats)
        folders = FoldersModel(seats: seats)
    }

    var names: AccountNames {
        AccountNames(hidesPrivateData: preferences.hidesPrivateData, order: accounts.items.map(\.id))
    }

    func togglePrivateData() {
        preferences.hidesPrivateData.toggle()
        // Its text was worded with the names shown until now.
        notices.clear()
    }

    func fail(_ error: Error) {
        notices.fail(names.redact(error.userMessage, accounts: accounts.accounts))
    }

    // MARK: - Lifecycle

    func start() {
        clock.start()
        notifier.onContinue = { [weak self] id in
            Task { @MainActor [weak self] in await self?.continueSession(id: id) }
        }
        let legacy = preferences.takeLegacyAutoSwitch()
        Task {
            await limits.load(legacyAutoSwitch: legacy)
            await accounts.load()
            await limits.loadPending()
            await folders.load()
            await refreshShellIntegration()
            await startWatching()
            restartRefreshing()
        }
        watchDesktop()
    }

    func menuOpened() {
        // Not awaited by the menu: closing it would cancel the fetches, which
        // would then count as network errors and back off.
        Task {
            await accounts.load()
            await limits.loadPending()
            await refreshUsage()
        }
    }

    func refreshUsage(force: Bool = false) async {
        await usage.refresh(force: force)
        await leaveFullDefault()
    }

    func restartRefreshing() {
        refreshing?.cancel()
        let interval = max(3, preferences.refreshMinutes) * 60
        refreshing = Task { [weak self] in
            await self?.refreshUsage()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                // A child of this task would be cancelled with it when the
                // interval changes in the middle of a fetch.
                Task { [weak self] in
                    await self?.accounts.load()
                    await self?.refreshUsage()
                }
            }
        }
    }

    private func startWatching() async {
        let watcher = SeatWatcher(
            root: seats.root, mainConfig: seats.mainSeat.configDir, usageFile: UsageCache.url
        ) { [weak self] changes in
            Task { @MainActor [weak self] in await self?.apply(changes) }
        }
        await offMain { watcher.createFolders() }
        watcher.start()
        self.watcher = watcher
    }

    /// Session records change on every reply and Claude Code rewrites an
    /// account's `.claude.json` many times an hour; read again only what
    /// changed.
    private func apply(_ changes: Set<SeatWatcher.Change>) async {
        var request = AccountLoadRequest()
        for change in changes {
            switch change {
            case .seats: request.everything = true
            case let .seat(slug): request.seats.insert(slug)
            case .sessions: request.sessions = true
            case .usage, .limits, .settings, .folders: break
            }
        }
        if !request.isEmpty { await accounts.load(request) }
        // Usage is matched to each account's login, so it comes after the load.
        if changes.contains(.usage) { await usage.mergeCache() }
        if changes.contains(.settings) { await limits.load() }
        if changes.contains(.folders) { await folders.load() }
        if changes.contains(.limits) || request.sessions { await updatePending() }
    }

    private func updatePending() async {
        let known = Set(limits.pending.map(\.id))
        await limits.loadPending()
        guard preferences.notifiesAtLimit else { return }
        for event in limits.pending where !known.contains(event.id) {
            notifier.notify(limitOffer(for: event), id: event.id)
        }
    }

    /// Claude Desktop starts and quits outside the app.
    private func watchDesktop() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            desktopObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == DesktopProfileStore.bundleIdentifier else { return }
                Task { @MainActor [weak self] in await self?.accounts.load(AccountLoadRequest(desktop: true)) }
            })
        }
    }
}
