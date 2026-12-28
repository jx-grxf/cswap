import CSwapKit
import Foundation

extension CSwapCLI {
    static func openDashboard(_ start: DashboardStart) -> Never {
        switch Dashboard(store: store, start: start).run() {
        case .quit: exit(0)
        case let .start(seat):
            do { try TabSession.exec(seat, store: store) } catch { fail(describe(error)) }
        }
    }
}

/// Owns the state and the main loop. One thread reads keys, changes the state
/// and draws; everything that touches the disk for long, the network or other
/// processes runs elsewhere and reports back through the mailbox.
final class Dashboard {
    enum Outcome {
        case quit
        /// Claude Code takes over this terminal.
        case start(Seat)
    }

    static let lookInterval: TimeInterval = 3
    static let usageInterval: TimeInterval = 180
    static let accountsInterval: TimeInterval = 300

    let store: SeatStore
    let terminal = Terminal()
    private(set) lazy var mailbox = Mailbox<Dashboard>(wake: terminal.wake)
    private let refresher = UsageRefresher()
    private let loader: DashboardLoader
    private var renderer: FrameRenderer
    private var decoder = KeyDecoder()

    var state = DashboardState()
    var outcome: Outcome?

    private var marks = DashboardLoader.Marks()
    private var isLooking = false
    private var isLoadingAccounts = false
    private var needsAccounts = false
    private var nextLook = Date()
    private var nextAccounts = Date()
    private var usageTried: [String: Date] = [:]
    /// From `cswap stats <name>`, until the first snapshot names the buckets.
    private var requestedStatsAccount: String?

    init(store: SeatStore, start: DashboardStart) {
        self.store = store
        loader = DashboardLoader(store: store)
        renderer = FrameRenderer(
            color: ProcessInfo.processInfo.environment["NO_COLOR"].map(\.isEmpty) != false,
            unicode: Terminal.supportsUnicode
        )
        state.tab = start.tab
        state.stats.range = start.statsRange
        requestedStatsAccount = start.statsAccount
        state.folder = CSwapCLI.abbreviate(FileManager.default.currentDirectoryPath)
    }

    // MARK: - Loop

    func run() -> Outcome {
        fflush(stdout)
        terminal.enter()
        defer { terminal.leave() }
        loadAccounts()
        if state.tab == .stats { openStats() }
        if state.tab == .settings { loadChecks() }

        while true {
            for message in mailbox.take() { message(self) }
            if let outcome { return outcome }
            startDueWork()
            draw()
            let events = terminal.wait(timeout: decoder.patience ?? timeUntilNextWork())
            if events.isEmpty, decoder.patience != nil { decoder.flush().forEach(handle) }
            for event in events {
                switch event {
                case let .input(bytes): decoder.feed(bytes).forEach(handle)
                case .resized, .resumed: renderer.invalidate()
                case .woken: break
                case let .terminated(signal): end(with: signal)
                }
            }
            if let outcome { return outcome }
        }
    }

    /// The next frame is drawn in full.
    func redraw() { renderer.invalidate() }

    private func draw() {
        let size = terminal.size
        let frame = renderer.render(DashboardFrame.draw(state, columns: size.columns, rows: size.rows))
        if !frame.isEmpty { terminal.write(frame) }
    }

    /// Ends the way the signal would have, so the parent sees why.
    private func end(with number: Int32) -> Never {
        terminal.leave()
        signal(number, SIG_DFL)
        kill(getpid(), number)
        exit(128 + number)
    }

    private func timeUntilNextWork() -> TimeInterval {
        let next = [nextLook, state.message?.until].compactMap { $0 }.min() ?? nextLook
        return max(0.01, next.timeIntervalSinceNow)
    }

    private func startDueWork() {
        let now = Date()
        if let message = state.message, message.until <= now { state.message = nil }
        guard now >= nextLook else { return }
        nextLook = now.addingTimeInterval(Self.lookInterval)
        if now >= nextAccounts { loadAccounts() }
        look()
        refreshUsage()
    }

    // MARK: - Background work

    /// Runs `work` off this thread, then `finish` on it.
    func background<T: Sendable>(_ work: @escaping @Sendable () -> T, then finish: @escaping @Sendable (Dashboard, T) -> Void) {
        let mailbox = mailbox
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work()
            mailbox.post { finish($0, result) }
        }
    }

    /// Accounts, logins and Desktop windows. Reads the Keychain once per account.
    func loadAccounts() {
        guard !isLoadingAccounts else {
            needsAccounts = true
            return
        }
        isLoadingAccounts = true
        nextAccounts = Date().addingTimeInterval(Self.accountsInterval)
        let store = store
        background({
            (AccountLoader(store: store).load(AccountLoadRequest(everything: true)), UsageCache.load(), DashboardLoader(store: store).setup(),
             LimitEventStore(seats: store).pending())
        }) { dashboard, result in
            let (loaded, usage, setup, events) = result
            dashboard.isLoadingAccounts = false
            dashboard.state.accounts = loaded.seats
            dashboard.state.limitEvents = events
            dashboard.state.isLoaded = true
            dashboard.apply(setup)
            dashboard.apply(usage)
            dashboard.refreshUsage()
            if dashboard.needsAccounts {
                dashboard.needsAccounts = false
                dashboard.loadAccounts()
            }
        }
    }

    private func look() {
        guard state.isLoaded, !isLooking else { return }
        isLooking = true
        let (loader, accounts, marks) = (loader, state.accounts, marks)
        background({ loader.look(at: accounts, since: marks) }) { dashboard, result in
            let (change, marks) = result
            dashboard.isLooking = false
            dashboard.marks = marks
            for index in dashboard.state.accounts.indices {
                if let sessions = change.sessions[dashboard.state.accounts[index].id] { dashboard.state.accounts[index].sessions = sessions }
            }
            dashboard.state.limitEvents = change.limitEvents
            if let usage = change.usage { dashboard.apply(usage) }
            if let setup = change.setup {
                dashboard.apply(setup)
                if setup.slugs != dashboard.state.accounts.map(\.id) { dashboard.loadAccounts() }
            }
            if !change.loggedIn.isEmpty { dashboard.loadAccounts() }
        }
    }

    private func apply(_ setup: DashboardLoader.Setup) {
        state.activeSlug = setup.activeSlug
        state.preferredSlug = setup.preferredSlug
        state.settings = setup.settings
        state.bindings = setup.bindings
    }

    /// Numbers of another login the account had before don't count.
    private func apply(_ usage: [String: UsageSnapshot]) {
        for account in state.accounts {
            state.usage[account.id] = usage[account.id].flatMap { $0.belongs(to: account.email) ? $0 : nil }
        }
    }

    /// Asks for the limits that are out of date. The shared cache answers for
    /// accounts the app or another terminal just checked.
    func refreshUsage(force: Bool = false) {
        guard state.isLoaded, !state.isCheckingLimits else { return }
        let now = Date()
        let due = state.accounts.filter { account in
            guard account.isLoggedIn else { return false }
            if force { return true }
            return state.usage[account.id]?.isStale != false
                && now.timeIntervalSince(usageTried[account.id] ?? .distantPast) > Self.usageInterval
        }
        guard !due.isEmpty else { return }
        for account in due { usageTried[account.id] = now }
        state.isCheckingLimits = true
        let (refresher, mailbox, seats) = (refresher, mailbox, due.map(\.seat))
        Task.detached {
            let readings = await refresher.refresh(seats, force: force)
            mailbox.post { dashboard in
                dashboard.state.isCheckingLimits = false
                for (slug, reading) in readings {
                    dashboard.state.usage[slug] = reading.snapshot
                    dashboard.state.problems[slug] = reading.problem
                }
            }
        }
    }

    func loadChecks() {
        let store = store
        background({ (SetupCheck.all(store: store), LimitHook(seats: store).isInstalled) }) { dashboard, result in
            (dashboard.state.checks, dashboard.state.isLimitHookInstalled) = result
        }
    }

    // MARK: - Stats

    func openStats() {
        guard state.stats.snapshot == nil else {
            if Date().timeIntervalSince(state.stats.snapshot?.updatedAt ?? .distantPast) > 60 { readStats() }
            return
        }
        guard !state.stats.isReading else { return }
        let stats = StatsStore(seats: store)
        state.stats.isReading = true
        background({ (stats.cached(), PriceStore(stats: stats).cached()) }) { dashboard, result in
            dashboard.state.stats.isReading = false
            if let snapshot = result.0 { dashboard.show(snapshot, prices: result.1) }
            dashboard.readStats()
        }
    }

    func readStats() {
        guard !state.stats.isReading else { return }
        state.stats.isReading = true
        let stats = StatsStore(seats: store)
        background({ stats.refresh() }) { dashboard, snapshot in
            dashboard.state.stats.isReading = false
            dashboard.show(snapshot, prices: nil)
        }
        let mailbox = mailbox
        Task.detached {
            let prices = await PriceStore(stats: stats).load()
            mailbox.post { dashboard in
                dashboard.prices = prices
                dashboard.updateFigures()
            }
        }
    }

    private(set) var prices = PriceBook.empty

    private func show(_ snapshot: StatsSnapshot, prices: PriceBook?) {
        state.stats.snapshot = snapshot
        if let prices { self.prices = prices }
        if let name = requestedStatsAccount, let bucket = snapshot.buckets.first(where: { $0.seatSlug == name }) {
            state.stats.selection = .bucket(bucket)
            requestedStatsAccount = nil
        }
        if !state.stats.selections.contains(state.stats.selection) { state.stats.selection = .all }
        updateFigures()
    }

    func updateFigures() {
        guard let snapshot = state.stats.snapshot else { return }
        state.stats.figures = StatsFigures(
            snapshot: snapshot, selection: state.stats.selection, range: state.stats.range, prices: prices
        )
    }

    // MARK: - Messages

    func say(_ text: String) { show(text, symbol: "✓", style: .active, seconds: 6) }
    func warn(_ text: String) { show(text, symbol: "!", style: .attention, seconds: 12) }

    private func show(_ text: String, symbol: String, style: TextStyle, seconds: TimeInterval) {
        state.message = .init(
            text: TextWidth.printable(text), symbol: symbol, style: style, until: Date().addingTimeInterval(seconds)
        )
    }
}
