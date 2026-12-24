import Foundation

/// Token usage per account, read from Claude Code's transcripts.
///
/// Every seat links `projects/` to `~/.claude/projects`, so the transcripts
/// are shared and Claude Code's own /stats in each seat counts all of them.
/// Prompt history (`history.jsonl`) is not shared, and that is what ties a
/// reply to an account: it belongs to the seat in which the latest prompt of
/// its session was typed. `/swap` therefore splits a session correctly.
///
/// Results live in `<root>/.stats/usage.json` and are kept after Claude Code
/// deletes old transcripts, so history only grows. Each refresh reads just
/// the bytes appended since the last one.
public struct StatsStore: Sendable {
    public let seats: SeatStore

    public init(seats: SeatStore = SeatStore()) {
        self.seats = seats
    }

    public var directory: URL { seats.root.appendingPathComponent(".stats") }
    var cacheURL: URL { directory.appendingPathComponent("usage.json") }

    /// Last saved result without reading any transcript.
    public func cached() -> StatsSnapshot? {
        guard let cache = loadCache() else { return nil }
        return snapshot(from: cache, updatedAt: modificationDate(of: cacheURL) ?? Date())
    }

    /// Reads new transcript lines, saves the cache and returns the result.
    public func refresh() -> StatsSnapshot {
        let seatList = seats.seats()
        let cutoff = seatsCutoff(seatList)
        let timeZone = TimeZone.current.identifier

        var cache = loadCache() ?? StatsCache(timeZone: timeZone, cutoff: cutoff)
        if cache.version != StatsCache.currentVersion || cache.timeZone != timeZone || (cache.cutoff == nil && cutoff != nil) {
            cache = StatsCache(timeZone: timeZone, cutoff: cutoff)
        }

        let owners = SessionOwners(seats: seats, seatList: seatList)
        cache.accountOwners.merge(owners.byAccount) { _, new in new }
        cache.configOwners.merge(owners.byConfigDir) { _, new in new }
        let attribution = Attribution(
            history: HistoryIndex(seats: seatList),
            accountOwners: cache.accountOwners,
            configOwners: cache.configOwners,
            cutoff: cache.cutoff
        )
        let jobs = scanJobs(for: seatList, cache: &cache)
        let results = parse(jobs)

        var seen = Set<UInt64>()
        for state in cache.files.values { state.forEachHash { seen.insert($0) } }

        let dayFormatter = Self.dayFormatter()
        for (job, result) in zip(jobs, results) {
            guard let result else { continue }
            var state = cache.files[job.path] ?? TranscriptFileState(inode: job.inode)
            var rows = Dictionary(uniqueKeysWithValues: state.rows.map { (RowKey($0), $0) })
            var spans = Dictionary(uniqueKeysWithValues: state.sessions.map { (SpanKey($0), $0) })
            var hashes = state.hashList

            for record in result.records {
                let day = dayFormatter.string(from: record.date)
                state.rawTokens["\(day)|\(record.model)", default: 0] += record.tokens.total
                guard seen.insert(record.hash).inserted else { continue }
                hashes.append(record.hash)
                let bucket = job.owner.map(StatsBucket.seat) ?? attribution.bucket(session: record.session, at: record.date, source: record.source)
                let source = record.source

                let rowKey = RowKey(bucket: bucket, day: day, model: record.model, source: source)
                var row = rows[rowKey] ?? UsageRow(bucket: bucket, day: day, model: record.model, tokens: TokenCounts(), messages: 0, source: source)
                row.tokens += record.tokens
                row.messages += 1
                rows[rowKey] = row

                let spanKey = SpanKey(id: record.session, bucket: bucket)
                var span = spans[spanKey] ?? SessionSpan(id: record.session, bucket: bucket, first: record.date, last: record.date, messages: 0)
                span.first = min(span.first, record.date)
                span.last = max(span.last, record.date)
                span.messages += 1
                spans[spanKey] = span
            }

            state.inode = job.inode
            state.offset = job.startOffset + result.consumed
            state.rows = Array(rows.values)
            state.sessions = Array(spans.values)
            state.hashList = hashes
            cache.files[job.path] = state
        }

        for (key, tokens) in ClaudeStatsCache.dailyTokens(seats: seatList) {
            cache.claudeDaily[key] = max(cache.claudeDaily[key] ?? 0, tokens)
        }

        saveCache(cache)
        return snapshot(from: cache, updatedAt: Date())
    }

    // MARK: - Finding transcripts

    struct ScanJob {
        var path: String
        var inode: UInt64
        var startOffset: UInt64
        /// Set when the transcripts sit in a seat's own, unshared `projects/`.
        var owner: String?
    }

    /// Transcript files with bytes not read yet. A file that was replaced or
    /// shrank is read again from the start.
    private func scanJobs(for seatList: [Seat], cache: inout StatsCache) -> [ScanJob] {
        let fm = FileManager.default
        var roots: [(URL, String?)] = []
        let shared = seats.mainSeat.configDir.appendingPathComponent("projects").resolvingSymlinksInPath()
        roots.append((shared, nil))
        for seat in seatList where !seat.isMain {
            let own = seat.configDir.appendingPathComponent("projects").resolvingSymlinksInPath()
            if own.path != shared.path, isDirectory(own) { roots.append((own, seat.slug)) }
        }

        var jobs: [ScanJob] = []
        for (root, owner) in roots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                      let size = (attributes[.size] as? NSNumber)?.uint64Value,
                      let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
                else { continue }
                let path = url.path
                var start: UInt64 = 0
                if let state = cache.files[path] {
                    if state.inode == inode, size >= state.offset {
                        if size == state.offset { continue }
                        start = state.offset
                    } else {
                        cache.files[path] = nil
                    }
                }
                jobs.append(ScanJob(path: path, inode: inode, startOffset: start, owner: owner))
            }
        }
        return jobs.sorted { $0.path < $1.path }
    }

    /// When the first extra account was created. Usage before it goes to
    /// "Before accounts".
    private func seatsCutoff(_ seatList: [Seat]) -> Date? {
        seatList.filter { !$0.isMain }
            .compactMap { try? $0.configDir.resourceValues(forKeys: [.creationDateKey]).creationDate }
            .min()
    }

    // MARK: - Parsing

    struct MessageRecord {
        var hash: UInt64
        var session: String
        var date: Date
        var model: String
        var tokens: TokenCounts
        var source: String?
    }

    struct ParseResult {
        var records: [MessageRecord]
        /// Bytes up to and including the last complete line.
        var consumed: UInt64
    }

    private func parse(_ jobs: [ScanJob]) -> [ParseResult?] {
        let results = LockedArray<ParseResult>(count: jobs.count)
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            results[index] = TranscriptParser.parse(path: jobs[index].path, from: jobs[index].startOffset)
        }
        return results.values
    }

    // MARK: - Snapshot

    private func snapshot(from cache: StatsCache, updatedAt: Date) -> StatsSnapshot {
        var rows: [RowKey: UsageRow] = [:]
        var spans: [SpanKey: SessionSpan] = [:]
        for state in cache.files.values {
            for row in state.rows {
                let key = RowKey(row)
                if var existing = rows[key] {
                    existing.tokens += row.tokens
                    existing.messages += row.messages
                    rows[key] = existing
                } else {
                    rows[key] = row
                }
            }
            for span in state.sessions {
                let key = SpanKey(span)
                if var existing = spans[key] {
                    existing.first = min(existing.first, span.first)
                    existing.last = max(existing.last, span.last)
                    existing.messages += span.messages
                    spans[key] = existing
                } else {
                    spans[key] = span
                }
            }
        }
        for row in ClaudeStatsCache.deletedUsage(cache: cache, counted: Array(rows.values)) {
            rows[RowKey(row)] = row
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

    // MARK: - Cache file

    private func loadCache() -> StatsCache? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(StatsCache.self, from: data)
    }

    private func saveCache(_ cache: StatsCache) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(cache) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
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

// MARK: - Cache format

struct StatsCache: Codable {
    static let currentVersion = 7

    var version = currentVersion
    var timeZone: String
    var cutoff: Date?
    var files: [String: TranscriptFileState] = [:]
    /// Session id → seat from Claude Desktop's per-account session records.
    /// Kept because Desktop and T3 Code prune their own records over time.
    var accountOwners: [String: String] = [:]
    /// Session id → seat from T3 Code's provider runs and from
    /// `<seat>/sessions/<pid>.json` while a session ran.
    var configOwners: [String: String] = [:]
    /// Claude Code's own daily tokens per model (`day|model`), the highest
    /// value any seat's `stats-cache.json` ever showed.
    var claudeDaily: [String: Int] = [:]

    init(timeZone: String, cutoff: Date?) {
        self.timeZone = timeZone
        self.cutoff = cutoff
    }
}

struct TranscriptFileState: Codable {
    var inode: UInt64
    var offset: UInt64 = 0
    var rows: [UsageRow] = []
    var sessions: [SessionSpan] = []
    /// Hashes of every reply counted from this file, packed as little-endian
    /// UInt64s. Claude Code writes one line per content block with the same
    /// usage, and forked sessions copy earlier replies into a new file.
    var hashes = Data()
    /// Tokens per `day|model` counted the way Claude Code's /stats does: every
    /// line, duplicates included. Compared with `claudeDaily` to find usage
    /// whose transcripts are gone.
    var rawTokens: [String: Int] = [:]

    init(inode: UInt64) {
        self.inode = inode
    }

    var hashList: [UInt64] {
        get {
            hashes.withUnsafeBytes { raw in
                (0..<(raw.count / 8)).map { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 8, as: UInt64.self)) }
            }
        }
        set {
            hashes = newValue.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }

    func forEachHash(_ body: (UInt64) -> Void) {
        hashes.withUnsafeBytes { raw in
            for index in 0..<(raw.count / 8) {
                body(UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)))
            }
        }
    }
}

struct RowKey: Hashable {
    var bucket: StatsBucket
    var day: String
    var model: String
    var source: String?

    init(bucket: StatsBucket, day: String, model: String, source: String?) {
        self.bucket = bucket
        self.day = day
        self.model = model
        self.source = source
    }

    init(_ row: UsageRow) {
        self.init(bucket: row.bucket, day: row.day, model: row.model, source: row.source)
    }
}

struct SpanKey: Hashable {
    var id: String
    var bucket: StatsBucket

    init(id: String, bucket: StatsBucket) {
        self.id = id
        self.bucket = bucket
    }

    init(_ span: SessionSpan) {
        self.init(id: span.id, bucket: span.bucket)
    }
}

// MARK: - Attribution

/// Prompt timestamps per session and seat, from each seat's `history.jsonl`.
struct HistoryIndex {
    private(set) var prompts: [String: [(date: Date, slug: String)]] = [:]

    init(seats: [Seat]) {
        struct Entry: Decodable {
            var sessionId: String?
            var timestamp: Double?
        }
        let decoder = JSONDecoder()
        for seat in seats {
            guard let data = try? Data(contentsOf: seat.configDir.appendingPathComponent("history.jsonl")) else { continue }
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let entry = try? decoder.decode(Entry.self, from: line),
                      let session = entry.sessionId, let ms = entry.timestamp else { continue }
                prompts[session, default: []].append((Date(timeIntervalSince1970: ms / 1000), seat.slug))
            }
        }
        for key in prompts.keys { prompts[key]?.sort { $0.date < $1.date } }
    }
}

/// Order: a session Claude Desktop started runs under Desktop's own login,
/// so its account is exact at any time. Before the first extra account
/// `~/.claude` may have been logged in to anyone. After that, the seat whose
/// history holds the latest prompt wins, then the config directory an app
/// (T3 Code, a live session record) started the session with.
struct Attribution {
    var history: HistoryIndex
    var accountOwners: [String: String]
    var configOwners: [String: String]
    var cutoff: Date?

    /// A reply arrives after its prompt; the slack covers clock rounding
    /// between the two files.
    private let slack: TimeInterval = 2

    func bucket(session: String, at date: Date, source: String?) -> StatsBucket {
        // Desktop also lists CLI sessions it only displays (Remote Control,
        // history); only the ones it started ran under its login.
        if source == "claude-desktop", let slug = accountOwners[session] { return .seat(slug) }
        if let cutoff, date < cutoff { return .beforeSeats }
        guard let prompts = history.prompts[session], let first = prompts.first else {
            return configOwners[session].map(StatsBucket.seat) ?? .unassigned
        }
        let limit = date.addingTimeInterval(slack)
        let latest = prompts.last { $0.date <= limit } ?? first
        return .seat(latest.slug)
    }
}

// MARK: - Line parser

enum TranscriptParser {
    private struct Line: Decodable {
        var type: String?
        var timestamp: String?
        var sessionId: String?
        var requestId: String?
        var uuid: String?
        var entrypoint: String?
        var message: Message?
    }

    private struct Message: Decodable {
        var id: String?
        var model: String?
        var usage: Usage?
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var output_tokens: Int?
        var cache_read_input_tokens: Int?
        var cache_creation_input_tokens: Int?
        var cache_creation: CacheCreation?
    }

    private struct CacheCreation: Decodable {
        var ephemeral_5m_input_tokens: Int?
        var ephemeral_1h_input_tokens: Int?
    }

    private static let assistantMarker = Array(#""type":"assistant""#.utf8)
    private static let usageMarker = Array(#""usage""#.utf8)

    static func parse(path: String, from offset: UInt64) -> StatsStore.ParseResult? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return nil }
        guard let data = try? handle.readToEnd(), !data.isEmpty else {
            return StatsStore.ParseResult(records: [], consumed: 0)
        }
        guard let lastNewline = data.lastIndex(of: UInt8(ascii: "\n")) else {
            return StatsStore.ParseResult(records: [], consumed: 0)
        }

        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()

        var records: [StatsStore.MessageRecord] = []
        let complete = data[data.startIndex...lastNewline]
        for line in complete.split(separator: UInt8(ascii: "\n")) {
            guard contains(line, assistantMarker), contains(line, usageMarker),
                  let entry = try? decoder.decode(Line.self, from: line),
                  entry.type == "assistant",
                  let message = entry.message, let usage = message.usage,
                  let session = entry.sessionId,
                  let stamp = entry.timestamp,
                  let date = iso.date(from: stamp) ?? isoPlain.date(from: stamp)
            else { continue }
            let model = message.model ?? "unknown"
            if model == "<synthetic>" { continue }

            let write = usage.cache_creation_input_tokens ?? 0
            let write1h = min(usage.cache_creation?.ephemeral_1h_input_tokens ?? 0, write)
            let tokens = TokenCounts(
                input: usage.input_tokens ?? 0,
                output: usage.output_tokens ?? 0,
                cacheRead: usage.cache_read_input_tokens ?? 0,
                cacheWrite5m: write - write1h,
                cacheWrite1h: write1h
            )
            let identity = message.id.map { "\($0)|\(entry.requestId ?? "")" } ?? entry.uuid ?? "\(path)|\(stamp)"
            records.append(StatsStore.MessageRecord(
                hash: fnv1a(identity), session: session, date: date, model: model, tokens: tokens, source: entry.entrypoint
            ))
        }
        return StatsStore.ParseResult(records: records, consumed: UInt64(complete.count))
    }

    private static func contains(_ haystack: Data.SubSequence, _ needle: [UInt8]) -> Bool {
        haystack.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                memmem(hay.baseAddress, hay.count, pin.baseAddress, pin.count) != nil
            }
        }
    }

    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// Fixed-size result buffer filled from `concurrentPerform`.
final class LockedArray<Element>: @unchecked Sendable {
    private var storage: [Element?]
    private let lock = NSLock()

    init(count: Int) {
        storage = Array(repeating: nil, count: count)
    }

    subscript(index: Int) -> Element? {
        get { lock.withLock { storage[index] } }
        set { lock.withLock { storage[index] = newValue } }
    }

    var values: [Element?] { lock.withLock { storage } }
}
