import Foundation

/// Prompt timestamps per session and seat, from each seat's `history.jsonl`.
struct HistoryIndex {
    var prompts: [String: [(date: Date, slug: String)]] = [:]

    init() {}

    init(seats: [Seat]) {
        struct Entry: Decodable {
            var sessionId: String?
            var timestamp: Double?
        }
        let decoder = JSONDecoder()
        for seat in seats {
            // Prompts with pasted text make this file large.
            _ = LineReader.read(path: seat.configDir.appendingPathComponent("history.jsonl").path, from: 0) { line in
                guard let base = line.baseAddress else { return }
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
                guard let entry = try? decoder.decode(Entry.self, from: data),
                      let session = entry.sessionId, let ms = entry.timestamp else { return }
                prompts[session, default: []].append((Date(timeIntervalSince1970: ms / 1000), seat.slug))
            }
        }
        for key in prompts.keys { prompts[key]?.sort { $0.date < $1.date } }
    }

    /// A removed account takes its history along. What earlier scans made of
    /// it stands in for the prompts that are gone.
    mutating func remember(_ spans: [SessionSpan]) {
        for span in spans {
            guard let slug = span.bucket.seatSlug else { continue }
            var known = prompts[span.id] ?? []
            guard !known.contains(where: { $0.slug == slug }) else { continue }
            known.insert((span.first, slug), at: known.firstIndex { $0.date > span.first } ?? known.endIndex)
            prompts[span.id] = known
        }
    }
}

/// Decides which account a reply belongs to, best evidence first:
///
/// 1. The account Claude Code notes in the transcript (`session-owner` lines,
///    since November 2026). It is the account the session *started* with:
///    after a move to another account the lines kept naming the first one. So
///    where the prompt history shows a later prompt in another seat, the
///    history wins.
/// 2. A session Claude Desktop started runs under Desktop's own login, so its
///    account is exact at any time.
/// 3. Before the first extra account `~/.claude` may have been logged in to
///    anyone.
/// 4. The seat whose history holds the latest prompt, then the config
///    directory an app (T3 Code, a live session record) started it with.
/// 5. For an account that no seat is logged in to any more, the seat that
///    used it at about the same time.
struct Attribution {
    var owners: [String: [OwnerChange]] = [:]
    /// claude.ai account id → seats logged in to it.
    var accountSeats: [String: [String]] = [:]
    var history = HistoryIndex()
    var accountOwners: [String: String] = [:]
    var configOwners: [String: String] = [:]
    var cutoff: Date?
    /// claude.ai account id → where its sessions were typed, by date.
    private var usedIn: [String: [(date: Date, slug: String)]] = [:]

    /// A reply arrives after its prompt; the slack covers clock rounding
    /// between the two files.
    private static let slack: TimeInterval = 2

    init() {}

    init(cache: StatsCache, history: HistoryIndex) {
        for state in cache.files.values {
            for change in state.owners { owners[change.session, default: []].append(change) }
        }
        for key in owners.keys { owners[key]?.sort { ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture) } }
        accountSeats = cache.accountSeats
        self.history = history
        accountOwners = cache.accountOwners
        configOwners = cache.configOwners
        cutoff = cache.cutoff
        for (session, changes) in owners where accountSeats[changes[0].account] == nil {
            guard let prompt = history.prompts[session]?.first else { continue }
            usedIn[changes[0].account, default: []].append(prompt)
        }
    }

    func bucket(session: String, at date: Date, source: String?) -> StatsBucket {
        let prompts = history.prompts[session] ?? []
        let latest = prompts.last { $0.date <= date.addingTimeInterval(Self.slack) }
        if let slug = owner(of: session, at: date, prompts: prompts, latest: latest) { return .seat(slug) }

        // Desktop also lists CLI sessions it only displays (Remote Control,
        // history); only the ones it started ran under its login.
        if source == "claude-desktop", let slug = accountOwners[session] { return .seat(slug) }
        if let cutoff, date < cutoff { return .beforeSeats }
        if let slug = (latest ?? prompts.first)?.slug ?? configOwners[session] { return .seat(slug) }
        return formerSeat(of: session, at: date).map(StatsBucket.seat) ?? .unassigned
    }

    private func formerSeat(of session: String, at date: Date) -> String? {
        guard let account = owners[session]?.first?.account else { return nil }
        let nearest = usedIn[account]?.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        return nearest.flatMap { abs($0.date.timeIntervalSince(date)) < 30 * 24 * 3600 ? $0.slug : nil }
    }

    /// Subagents write to files of their own without owner lines, but under
    /// the session's id, so they find the owner here too.
    private func owner(
        of session: String, at date: Date, prompts: [(date: Date, slug: String)], latest: (date: Date, slug: String)?
    ) -> String? {
        guard let changes = owners[session], let first = changes.first else { return nil }
        let index = changes.lastIndex { ($0.since ?? .distantFuture) <= date } ?? 0
        let change = index == 0 ? first : changes[index]
        guard let seats = accountSeats[change.account], !seats.isEmpty else { return nil }
        if let latest {
            if seats.contains(latest.slug) { return latest.slug }
            let since = index == 0 ? .distantPast : change.since ?? .distantPast
            if latest.date > since, prompts.contains(where: { seats.contains($0.slug) && $0.date < latest.date }) { return latest.slug }
        }
        return configOwners[session].flatMap { seats.contains($0) ? $0 : nil } ?? seats[0]
    }
}
