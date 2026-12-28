import Foundation
import CSwapKit
import SwiftUI

/// What the menu shows for one seat.
struct SeatInfo: Identifiable, Equatable {
    let seat: Seat
    var email: String?
    var organizationName: String?
    var planLabel: String?
    var isLoggedIn: Bool
    /// claude.ai account id from `.claude.json`, kept so matching Claude
    /// Desktop profiles doesn't parse that file again.
    var accountUUID: String?
    var sessions: [RunningSession]
    /// Claude Desktop profile logged in to this account, or the one CSwap
    /// created for it that is still waiting for its login.
    var desktop: DesktopProfile?
    /// The profile is logged in to a claude.ai account no seat uses.
    var desktopHasForeignLogin = false

    var runningSessions: Int { sessions.count }

    var id: String { seat.slug }
    var title: String { seat.isMain ? "main" : seat.slug }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published private(set) var seats: [SeatInfo] = []
    @Published private(set) var defaultSlug = Seat.mainSlug
    /// The account the user picked; differs from `defaultSlug` only while
    /// new sessions avoid it because it hit its limit.
    @Published private(set) var preferredSlug = Seat.mainSlug
    @Published private(set) var usage: [String: UsageSnapshot] = [:]
    @Published private(set) var usageProblems: [String: UsageProblem] = [:]
    @Published private(set) var isRefreshingUsage = false
    @Published private(set) var isShellIntegrationInstalled = false
    @Published var errorMessage: String?
    /// Confirmation of the last action; clears itself after a few seconds.
    @Published var lastAction: String? {
        didSet { scheduleLastActionClear() }
    }

    /// Masks addresses and account names for screenshots and recordings.
    @Published var hidesPrivateData = UserDefaults.standard.bool(forKey: "hidesPrivateData") {
        didSet { UserDefaults.standard.set(hidesPrivateData, forKey: "hidesPrivateData") }
    }

    @AppStorage("refreshIntervalMinutes") var refreshIntervalMinutes = 5
    @AppStorage("autoSwitchDefault") var autoSwitchDefault = true

    private let store = SeatStore()
    private lazy var desktopStore = DesktopProfileStore(seats: store)
    private let reader = SeatCredentialReader()
    private let fetcher = SeatUsageFetcher()
    private var refreshTimer: Timer?
    private var watcher: SeatWatcher?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastActionClear: Task<Void, Never>?
    private var pendingLoad = SeatLoadRequest()
    private var loadTask: Task<Void, Never>?
    /// Counts the app's own changes to the seat list and the default seat. A
    /// load that started before one of them is dropped and run again.
    private var localEdits = 0

    /// Per-seat "do not fetch before" gate. Respected even by forced
    /// refreshes — the usage endpoint budget (~30/hour/account) is precious.
    private var backoffUntil: [String: Date] = [:]
    private var failureCounts: [String: Int] = [:]

    var names: AccountNames {
        AccountNames(hidesPrivateData: hidesPrivateData, order: seats.map(\.id))
    }

    var preferredSeat: SeatInfo? {
        seats.first { $0.id == preferredSlug }
    }

    var defaultSeat: SeatInfo? {
        seats.first { $0.id == defaultSlug }
    }

    /// Another seat logged in to the same claude.ai account, usually after a
    /// `/login` inside the wrong seat. Both then share one quota.
    func duplicate(of info: SeatInfo) -> SeatInfo? {
        guard let email = info.email else { return nil }
        return seats.first { $0.id != info.id && $0.email?.caseInsensitiveCompare(email) == .orderedSame }
    }

    /// `duplicate(of:)`'s title for every seat that has one, keyed by slug:
    /// one pass for the whole menu instead of a scan of all seats per row.
    func duplicateTitles() -> [String: String] {
        var byEmail: [String: [SeatInfo]] = [:]
        for info in seats {
            guard let email = info.email else { continue }
            byEmail[email.lowercased(), default: []].append(info)
        }
        var titles: [String: String] = [:]
        for group in byEmail.values where group.count > 1 {
            for info in group {
                titles[info.id] = group.first { $0.id != info.id }?.title
            }
        }
        return titles
    }

    init() {
        usage = UsageCache.load()
        // The first load runs before the menu can open, so it never shows an
        // empty list; every later one runs off the main thread.
        show(seatLoader.load(SeatLoadRequest(everything: true), current: []))
        refreshShellIntegration()
        restartUsageTimer()
        startWatching()
        watchDesktopInstances()
    }

    /// Claude Desktop instances start and quit outside the app; follow them
    /// so the menu never offers to open one that already runs.
    private func watchDesktopInstances() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == DesktopProfileStore.bundleIdentifier else { return }
                Task { @MainActor [weak self] in self?.reloadDesktop() }
            }
            workspaceObservers.append(observer)
        }
    }

    func reloadDesktop() {
        Task { await load(SeatLoadRequest(desktop: true)) }
    }

    /// Follows what `cswap` and Claude Code change on disk.
    private func startWatching() {
        let watcher = SeatWatcher(
            seatsRoot: store.root,
            paths: [store.mainSeat.configDir.appendingPathComponent("sessions"), UsageCache.url.deletingLastPathComponent()],
            usageFile: UsageCache.url
        ) { [weak self] changes in
            Task { @MainActor [weak self] in self?.apply(changes) }
        }
        watcher.start()
        self.watcher = watcher
    }

    /// Session records change on every reply and Claude Code rewrites a
    /// seat's `.claude.json` many times an hour; read again only what changed.
    private func apply(_ changes: Set<SeatWatcher.Change>) {
        var request = SeatLoadRequest()
        for change in changes {
            switch change {
            case .seats: request.everything = true
            case let .seat(slug): request.seats.insert(slug)
            case .sessions: request.sessions = true
            case .usage: break
            }
        }
        let mergesUsage = changes.contains(.usage)
        guard !request.isEmpty else {
            if mergesUsage { mergeCachedUsage() }
            return
        }
        // Usage is matched to each seat's login, so merge it after the load.
        Task {
            await load(request)
            if mergesUsage { mergeCachedUsage() }
        }
    }

    /// Picks up usage `cswap` fetched, when it is newer than ours.
    private func mergeCachedUsage() {
        for (slug, snapshot) in UsageCache.load() where (usage[slug]?.fetchedAt ?? .distantPast) < snapshot.fetchedAt {
            guard let info = seats.first(where: { $0.id == slug }), snapshot.belongs(to: info.email) else { continue }
            usage[slug] = snapshot
            usageProblems[slug] = nil
        }
    }

    /// Rewrites the zsh snippet and `/swap` when they are installed, so an
    /// app update also updates them.
    private func refreshShellIntegration() {
        guard isShellIntegrationInstalled else { return }
        let linked = store.home.appendingPathComponent(".local/bin/cswap").path
        try? ShellIntegration(store: store).writeScript(cliPath: linked)
        _ = try? store.installSwapCommand()
    }

    // MARK: - Loading

    /// Reads every seat again. The work runs off the main thread, so the
    /// menu stays responsive with many accounts.
    func reload() async {
        await load(SeatLoadRequest(everything: true))
    }

    /// Reads one seat's login and profile again.
    func reload(seat slug: String) async {
        await load(SeatLoadRequest(seats: [slug]))
    }

    /// Loads run one at a time. A request made while one runs is merged into
    /// the next, and the caller resumes once the queue is empty, so its
    /// request is in `seats` by then.
    private func load(_ request: SeatLoadRequest) async {
        pendingLoad.merge(request)
        if loadTask == nil {
            loadTask = Task { [weak self] in await self?.runLoads() }
        }
        await loadTask?.value
    }

    private var seatLoader: SeatLoader {
        SeatLoader(store: store, reader: reader, desktopStore: desktopStore)
    }

    private func runLoads() async {
        let loader = seatLoader
        while !pendingLoad.isEmpty {
            let request = pendingLoad
            pendingLoad = SeatLoadRequest()
            let current = seats
            let edits = localEdits
            let result = await Task.detached(priority: .userInitiated) {
                loader.load(request, current: current)
            }.value
            if edits == localEdits {
                show(result)
            } else {
                pendingLoad.merge(SeatLoadRequest(everything: true))
            }
        }
        loadTask = nil
    }

    private func show(_ result: SeatLoadResult) {
        if seats != result.seats { seats = result.seats }
        // Numbers cached for another login of the same seat are wrong now.
        for info in seats where usage[info.id]?.belongs(to: info.email) == false {
            usage[info.id] = nil
        }
        if let slug = result.defaultSlug, slug != defaultSlug { defaultSlug = slug }
        if let slug = result.preferredSlug, slug != preferredSlug { preferredSlug = slug }
        if let installed = result.isShellIntegrationInstalled, installed != isShellIntegrationInstalled {
            isShellIntegrationInstalled = installed
        }
    }

    // MARK: - Usage

    func refreshUsage(force: Bool = false) async {
        guard !isRefreshingUsage else { return }
        isRefreshingUsage = true
        defer { isRefreshingUsage = false }

        mergeCachedUsage()

        let now = Date()
        let work = seats.map(\.seat).filter { seat in
            if let gate = backoffUntil[seat.slug], gate > now { return false }
            return force || usage[seat.slug]?.isStale != false
        }

        await withTaskGroup(of: (String, UsageSnapshot?, UsageProblem?).self) { group in
            for seat in work {
                let cached = usage[seat.slug]
                group.addTask { [fetcher] in
                    let (snapshot, problem) = await fetcher.fetch(seat, cached: cached, force: force)
                    return (seat.slug, snapshot, problem)
                }
            }
            for await (slug, snapshot, problem) in group {
                usage[slug] = snapshot
                usageProblems[slug] = problem
                if let problem {
                    scheduleBackoff(for: slug, after: problem)
                } else {
                    failureCounts[slug] = 0
                    backoffUntil[slug] = nil
                }
            }
        }

        UsageCache.save(usage)
        switchDefaultIfExhausted()
    }

    /// When the default account's 5h or weekly window is full, new sessions would
    /// start blocked. Hand them to the account with the most room, and give them
    /// back to the user's own default once that has room again.
    private func switchDefaultIfExhausted() {
        guard let current = defaultSeat else { return }
        if let preferred = preferredSeat, preferred.id != current.id,
           !autoSwitchDefault || (preferred.isLoggedIn && headroom(preferred) > 5) {
            moveNewSessions(to: preferred)
            if autoSwitchDefault {
                lastAction = "\(names.name(preferred)) has room again — new sessions use it again."
            }
            return
        }
        guard autoSwitchDefault, let room = usage[current.id]?.headroom, room <= 1 else { return }
        let candidates = seats.filter { info in
            guard info.id != current.id, info.isLoggedIn, duplicate(of: info)?.id != current.id else { return false }
            return headroom(info) > 5
        }
        guard let best = candidates.max(by: { headroom($0) < headroom($1) }) else { return }
        moveNewSessions(to: best)
        lastAction = "\(names.name(current)) is at its limit — new sessions now use \(names.label(best)) until it has room again. Move running ones: /swap"
    }

    private func moveNewSessions(to info: SeatInfo) {
        do {
            try store.setTemporaryDefault(info.seat)
            localEdits += 1
            defaultSlug = info.id
            preferredSlug = store.preferredSeat().slug
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    private func scheduleBackoff(for slug: String, after problem: UsageProblem) {
        let failures = (failureCounts[slug] ?? 0) + 1
        failureCounts[slug] = failures

        switch problem {
        case let .rateLimited(retryAt):
            // 429: honor Retry-After (capped), else hold off for a full
            // 5 minutes minimum — the hourly budget is already gone.
            let holdOff = retryAt?.timeIntervalSinceNow ?? 0
            backoffUntil[slug] = Date().addingTimeInterval(min(max(holdOff, 300), 900))
        case .notLoggedIn, .idle:
            // Cheap local checks; look again on the next timer tick.
            backoffUntil[slug] = nil
        case .unauthorized:
            backoffUntil[slug] = Date().addingTimeInterval(300)
        case .network:
            let delay = min(60 * pow(2, Double(failures - 1)), 600)
            backoffUntil[slug] = Date().addingTimeInterval(delay)
        }
    }

    func restartUsageTimer() {
        refreshTimer?.invalidate()
        let interval = TimeInterval(max(3, refreshIntervalMinutes)) * 60
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reload()
                await self?.refreshUsage()
            }
        }
    }

    // MARK: - Default seat

    /// Makes `seat` the account plain `claude` starts. Running sessions keep
    /// their account; nothing about any login changes.
    func makeDefault(_ info: SeatInfo) {
        do {
            try store.setDefault(info.seat)
            localEdits += 1
            defaultSlug = info.id
            preferredSlug = info.id
            lastAction = "New sessions use \(names.label(info)). Move a running session: /swap"
            errorMessage = nil
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    /// Makes the logged-in seat with the most quota left the default.
    func makeBestDefault() {
        let candidates = seats.filter { $0.isLoggedIn && usage[$0.id]?.fiveHour != nil }
        guard let best = candidates.max(by: { headroom($0) < headroom($1) }) else {
            errorMessage = "No account has usage data yet."
            return
        }
        makeDefault(best)
    }

    private func headroom(_ info: SeatInfo) -> Double {
        usage[info.id]?.headroom ?? -1
    }

    // MARK: - Seat management

    func addSeat(named slug: String, email: String?) -> Bool {
        do {
            let seat = try store.create(slug: slug)
            localEdits += 1
            // Listed at once as not logged in; the background load fills it in.
            let index = seats.firstIndex { !$0.seat.isMain && $0.id > slug } ?? seats.endIndex
            seats.insert(SeatInfo(seat: seat, isLoggedIn: false, sessions: []), at: index)
            logIn(seat, email: email)
            Task { await reload() }
            return true
        } catch {
            errorMessage = friendlyMessage(error)
            return false
        }
    }

    /// Opens a terminal running the browser login for `seat`. Claude Code
    /// creates and owns the credential; the app only watches for it.
    func logIn(_ seat: Seat, email: String? = nil) {
        var arguments = ["login", seat.slug]
        if let email, !email.isEmpty { arguments += ["--email", email] }
        runCLIInTerminal(arguments)
    }

    /// Starts the seat through the shell integration when it's installed,
    /// so `/swap` in that window restarts in the same tab.
    func openSession(_ info: SeatInfo) {
        let slug = TerminalLauncher.shellQuoted(info.id)
        let fallback = cliCommand([info.id])
        guard let fallback else { return }
        let command = "if typeset -f _cswap_session >/dev/null; then _cswap_session \(slug) --; else \(fallback); fi"
        do {
            try TerminalLauncher.run(command)
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    /// Moves a running session to `target`, the same way `/swap` does.
    func move(_ session: RunningSession, to target: SeatInfo) {
        let cliPath = store.home.appendingPathComponent(".local/bin/cswap").path
        let cli = FileManager.default.isExecutableFile(atPath: cliPath) ? cliPath : (Self.bundledCLI?.path ?? cliPath)
        do {
            let handoff = try SessionMover(store: store).move(session, to: target.seat, cliPath: cli)
            let place = handoff == .sameTab ? "in its tab" : "in a new terminal window"
            lastAction = "\(session.title) continues with \(names.label(target)) \(place)"
            errorMessage = nil
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    /// Accounts a session in `info` can move to: logged in, another login.
    func moveTargets(from info: SeatInfo) -> [SeatInfo] {
        seats.filter { other in
            guard other.id != info.id, other.isLoggedIn else { return false }
            guard let mine = info.email, let theirs = other.email else { return true }
            return mine.caseInsensitiveCompare(theirs) != .orderedSame
        }
    }

    func remove(_ info: SeatInfo) {
        let name = names.name(info)
        do {
            try store.remove(info.seat)
            localEdits += 1
            seats.removeAll { $0.id == info.id }
            defaultSlug = store.defaultSeat().slug
            preferredSlug = store.preferredSeat().slug
            usage[info.id] = nil
            usageProblems[info.id] = nil
            UsageCache.save(usage)
            Task { await reload() }
            lastAction = "Removed \(name)"
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    func revealInFinder(_ info: SeatInfo) {
        NSWorkspace.shared.activateFileViewerSelecting([info.seat.configDir])
    }

    // MARK: - Command-line tool

    /// The `cswap` binary shipped inside the app bundle.
    static var bundledCLI: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/cswap")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Links `~/.local/bin/cswap` and loads the shell integration from the
    /// shell's startup file, by running the bundled `cswap setup --yes`.
    func installShellIntegration() {
        guard let cli = Self.bundledCLI else {
            errorMessage = "The cswap tool is missing from the app bundle."
            return
        }
        let process = Process()
        process.executableURL = cli
        process.arguments = ["setup", "--yes"]
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                localEdits += 1
                // Setup also succeeds for a shell it cannot set up.
                isShellIntegrationInstalled = ShellIntegration(store: store).isInstalled
                lastAction = "cswap is set up — open a new terminal tab"
                errorMessage = nil
            } else {
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                errorMessage = message.isEmpty ? "cswap setup failed." : message
            }
        } catch {
            errorMessage = friendlyMessage(error)
        }
        Task { await reload() }
    }

    /// Shell command running `cswap` with `arguments`; prefers the stable
    /// link so terminals show a short command.
    private func cliCommand(_ arguments: [String]) -> String? {
        let linked = store.home.appendingPathComponent(".local/bin/cswap").path
        guard let cli = FileManager.default.isExecutableFile(atPath: linked) ? linked : Self.bundledCLI?.path else {
            errorMessage = "The cswap tool is missing from the app bundle."
            return nil
        }
        return ([cli] + arguments).map(TerminalLauncher.shellQuoted).joined(separator: " ")
    }

    private func runCLIInTerminal(_ arguments: [String]) {
        guard let command = cliCommand(arguments) else { return }
        do {
            try TerminalLauncher.run(command)
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    // MARK: - Claude Desktop

    var isDesktopInstalled: Bool { desktopStore.appURL != nil }

    func openDesktop(_ info: SeatInfo) {
        do {
            // Match the profiles again, since a Desktop sign-in can change
            // without an event, but with the account ids the last load read:
            // open(seat:) would parse every seat's .claude.json on the main
            // thread.
            let accounts = seats.map { (slug: $0.id, accountUUID: $0.accountUUID) }
            let profiles = desktopStore.assign(desktopStore.profiles(), toAccounts: accounts)[info.id] ?? []
            let profile = DesktopProfileStore.preferred(profiles)
            let isNew = profile == nil
            let result = try desktopStore.open(profile?.dataDir ?? desktopStore.newDataDir(for: info.seat))
            errorMessage = nil
            if isNew {
                lastAction = "New Claude Desktop window for \(names.name(info)): log in there as \(names.email(info) ?? "this account")"
            } else if result == .launched {
                lastAction = "Opened Claude Desktop for \(names.label(info))"
            }
            reloadDesktop()
        } catch {
            errorMessage = friendlyMessage(error)
        }
    }

    func quitDesktop(_ info: SeatInfo) {
        guard let profile = info.desktop else { return }
        desktopStore.quit(profile)
    }

    func revealDesktopFolder(_ info: SeatInfo) {
        guard let profile = info.desktop else { return }
        NSWorkspace.shared.activateFileViewerSelecting([profile.dataDir])
    }

    // MARK: - Helpers

    private func scheduleLastActionClear() {
        lastActionClear?.cancel()
        guard lastAction != nil else { return }
        lastActionClear = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.lastAction = nil
        }
    }

    private func friendlyMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
