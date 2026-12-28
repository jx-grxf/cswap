import Foundation

/// Token usage per account, read from Claude Code's transcripts.
///
/// Every seat links `projects/` to `~/.claude/projects`, so the transcripts
/// are shared and Claude Code's own /stats in each seat counts all of them.
/// `Attribution` ties each reply to an account.
///
/// Results live in `<root>/.stats/usage.json` and are kept after Claude Code
/// deletes old transcripts, so history only grows. Each refresh reads just
/// the bytes appended since the last one.
public struct StatsStore: Sendable {
    public let seats: SeatStore
    /// Nil follows the Mac.
    var timeZone: TimeZone?

    public init(seats: SeatStore = SeatStore()) {
        self.seats = seats
    }

    public var directory: URL { seats.root.appendingPathComponent(".stats") }
    var file: StatsCacheFile { StatsCacheFile(directory: directory) }

    /// Last saved result without reading any transcript.
    public func cached() -> StatsSnapshot? {
        guard let cache = file.load() else { return nil }
        return snapshot(from: cache, updatedAt: file.modified ?? Date())
    }

    /// Reads new transcript lines, saves the cache and returns the result.
    /// The first run reads every transcript, so app and `cswap` take turns:
    /// the second one finds the work done.
    public func refresh() -> StatsSnapshot {
        FileLock(url: directory.appendingPathComponent(".lock")).withLock(scan)
    }

    private func scan() -> StatsSnapshot {
        let seatList = seats.seats()
        var cache = file.load() ?? StatsCache()
        if cache.cutoff == nil { cache.cutoff = firstExtraSeat(seatList) }

        let owners = SessionOwners(seats: seats, seatList: seatList)
        cache.accountOwners.merge(owners.byAccount) { _, new in new }
        cache.configOwners.merge(owners.byConfigDir) { _, new in new }
        var accountSeats: [String: [String]] = [:]
        for seat in seatList {
            if let account = seats.profile(of: seat)?.accountUUID { accountSeats[account, default: []].append(seat.slug) }
        }
        cache.accountSeats.merge(accountSeats) { _, new in new }

        var history = HistoryIndex(seats: seatList)
        history.remember(cache.files.values.flatMap(\.sessions))

        let jobs = TranscriptScanner.jobs(seats: seats, seatList: seatList, cache: cache)
        let parts = TranscriptScanner.read(jobs)
        // Owners of all files first: a subagent's file comes before its session's.
        for (job, part) in zip(jobs, parts) {
            guard let part else { continue }
            var state = cache.files[job.path] ?? TranscriptFileState(inode: job.inode)
            if job.mode == .replace { state = TranscriptFileState(inode: job.inode) }
            state.add(owners: part.owners, firstReply: part.replies.first?.date)
            cache.files[job.path] = state
        }

        let attribution = Attribution(cache: cache, history: history)
        let days = DayNames(timeZone: timeZone ?? .current)
        var seen = Set<UInt64>()
        for state in cache.files.values { seen.formUnion(state.hashList) }
        for (job, part) in zip(jobs, parts) {
            guard let part else { continue }
            cache.files[job.path]?.add(part, job: job, seen: &seen, days: days) {
                attribution.bucket(session: $0.session, at: $0.date, source: $0.source)
            }
        }

        ClaudeStatsCache.merge(seats: seatList, into: &cache, days: days)
        file.save(cache)
        return snapshot(from: cache, updatedAt: Date())
    }

    /// When the first extra account was created.
    private func firstExtraSeat(_ seatList: [Seat]) -> Date? {
        seatList.filter { !$0.isMain }
            .compactMap { try? $0.configDir.resourceValues(forKeys: [.creationDateKey]).creationDate }
            .min()
    }

    // MARK: - Snapshot

    private func snapshot(from cache: StatsCache, updatedAt: Date) -> StatsSnapshot {
        let days = DayNames(timeZone: timeZone ?? .current)
        var rows: [RowKey: UsageRow] = [:]
        var spans: [SpanKey: SessionSpan] = [:]
        for state in cache.files.values {
            for row in state.rows {
                let key = RowKey(bucket: row.bucket, day: days.day(of: row.time), model: row.model, source: row.source)
                rows[key, default: UsageRow(key)].add(row)
            }
            for span in state.sessions {
                let key = SpanKey(span)
                spans[key] = spans[key].map { $0.merged(with: span) } ?? span
            }
        }
        for row in ClaudeStatsCache.deletedUsage(cache: cache, counted: Array(rows.values)) {
            rows[RowKey(bucket: row.bucket, day: row.day, model: row.model, source: row.source)] = row
        }
        let seatBuckets = seats.seats().map { StatsBucket.seat($0.slug) }
        let buckets = Set(seatBuckets).union(rows.keys.map(\.bucket)).sorted()
        return StatsSnapshot(
            rows: Array(rows.values),
            sessions: Array(spans.values),
            buckets: buckets,
            removedSeats: Set(buckets.compactMap(\.seatSlug)).subtracting(seatBuckets.compactMap(\.seatSlug)),
            updatedAt: updatedAt
        )
    }

    static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}

/// Everything the stats views need, already merged across transcript files.
public struct StatsSnapshot: Sendable {
    public var rows: [UsageRow]
    public var sessions: [SessionSpan]
    /// Current seats plus every bucket that has data, in display order.
    public var buckets: [StatsBucket]
    /// Slugs with data whose account has since been removed.
    public var removedSeats: Set<String>
    public var updatedAt: Date

    public var isEmpty: Bool { rows.isEmpty }
}

// MARK: - Counting

/// Local calendar days of half hours, each formatted once.
final class DayNames {
    private let formatter: DateFormatter
    private var known: [Int: String] = [:]

    init(timeZone: TimeZone = .current) {
        formatter = StatsStore.dayFormatter()
        formatter.timeZone = timeZone
    }

    func day(of slot: Int) -> String {
        if let day = known[slot] { return day }
        let day = formatter.string(from: Date(timeIntervalSince1970: Double(slot) * StoredRow.slotLength))
        known[slot] = day
        return day
    }

    func day(of time: StoredRow.Time) -> String {
        switch time {
        case let .slot(slot): return day(of: slot)
        case let .day(day): return day
        }
    }
}

extension TranscriptFileState {
    /// Continues the owner timeline with what a scan found.
    mutating func add(owners new: [OwnerChange], firstReply: Date?) {
        // An owner line at the end of the last scan had no reply yet.
        if let last = owners.indices.last, owners[last].since == nil { owners[last].since = firstReply }
        for change in new where owners.last.map({ $0.account != change.account || $0.session != change.session }) ?? true {
            owners.append(change)
        }
    }

    mutating func add(
        _ part: TranscriptPart, job: ScanJob, seen: inout Set<UInt64>, days: DayNames,
        bucket: (TranscriptReply) -> StatsBucket
    ) {
        struct Key: Hashable {
            var bucket: StatsBucket
            var time: StoredRow.Time
            var model: String
            var source: String?
        }
        var index = Dictionary(uniqueKeysWithValues: rows.enumerated().map {
            (Key(bucket: $1.bucket, time: $1.time, model: $1.model, source: $1.source), $0)
        })
        var spans = Dictionary(uniqueKeysWithValues: sessions.map { (SpanKey($0), $0) })
        var counted: [UInt64] = []

        for reply in part.replies where seen.insert(reply.hash).inserted {
            counted.append(reply.hash)
            let bucket = job.owner.map(StatsBucket.seat) ?? bucket(reply)
            let key = Key(bucket: bucket, time: .slot(StoredRow.slot(of: reply.date)), model: reply.model, source: reply.source)
            let position = index[key] ?? rows.count
            if position == rows.count {
                rows.append(StoredRow(bucket: key.bucket, time: key.time, model: key.model, source: key.source))
                index[key] = position
            }
            rows[position].messages += 1
            rows[position].tokens += reply.tokens
            for threshold in ModelPrice.longPromptThresholds where reply.tokens.prompt > threshold {
                rows[position].longPrompts[threshold, default: TokenCounts()] += reply.tokens
            }

            let span = SessionSpan(id: reply.session, bucket: bucket, first: reply.date, last: reply.date, messages: 1)
            spans[SpanKey(span)] = spans[SpanKey(span)].map { $0.merged(with: span) } ?? span
        }

        var raw: [String: Int] = [:]
        for (key, tokens) in part.rawTokens { raw["\(days.day(of: key.slot))|\(key.model)", default: 0] += tokens }
        // A rewritten file is read from its start again.
        rawTokens.merge(raw, uniquingKeysWith: job.mode == .keep ? { max($0, $1) } : { $0 + $1 })
        sessions = Array(spans.values)
        hashList += counted
        inode = job.inode
        offset = part.offset
        isOutdated = nil
    }
}

struct RowKey: Hashable {
    var bucket: StatsBucket
    var day: String
    var model: String
    var source: String?
}

extension UsageRow {
    init(_ key: RowKey) {
        self.init(bucket: key.bucket, day: key.day, model: key.model, tokens: TokenCounts(), messages: 0, source: key.source)
    }

    mutating func add(_ row: StoredRow) {
        tokens += row.tokens
        messages += row.messages
        longPrompts.merge(row.longPrompts, uniquingKeysWith: +)
    }
}

struct SpanKey: Hashable {
    var id: String
    var bucket: StatsBucket

    init(_ span: SessionSpan) {
        id = span.id
        bucket = span.bucket
    }
}

extension SessionSpan {
    func merged(with other: SessionSpan) -> SessionSpan {
        SessionSpan(
            id: id, bucket: bucket, first: min(first, other.first), last: max(last, other.last), messages: messages + other.messages
        )
    }
}
