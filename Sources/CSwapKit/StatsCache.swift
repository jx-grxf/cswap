import Foundation

/// What the scans so far found, in `<root>/.stats/usage.json`.
///
/// Claude Code deletes old transcripts, so for older usage this file is the
/// only record. A version, time zone or read problem therefore never starts
/// it over: `StatsCacheFile` migrates, and falls back to the previous copy.
struct StatsCache: Codable {
    static let currentVersion = 8

    var version = currentVersion
    /// When the first extra account was created. Usage before it goes to
    /// "Before accounts".
    var cutoff: Date?
    var files: [String: TranscriptFileState] = [:]
    /// Session id → seat from Claude Desktop's per-account session records.
    /// Kept because Desktop and T3 Code prune their own records over time.
    var accountOwners: [String: String] = [:]
    /// Session id → seat from T3 Code's provider runs and from
    /// `<seat>/sessions/<pid>.json` while a session ran.
    var configOwners: [String: String] = [:]
    /// claude.ai account id → seats logged in to it, as last seen, so usage
    /// keeps its name after a seat is removed or logged in to someone else.
    var accountSeats: [String: [String]] = [:]
    /// Claude Code's own daily tokens per model (`day|model`), the highest
    /// value any seat's `stats-cache.json` ever showed, from versions that
    /// counted every transcript line.
    var claudeDaily: [String: Int] = [:]
    /// The same from versions that count each reply once.
    var claudeDailyOnce: [String: Int] = [:]
}

struct TranscriptFileState: Codable {
    var inode: UInt64
    var offset: UInt64 = 0
    var rows: [StoredRow] = []
    var sessions: [SessionSpan] = []
    /// Hashes of every reply counted from this file, packed as little-endian
    /// UInt64s. Claude Code writes one line per content block with the same
    /// usage, and forked sessions copy earlier replies into a new file.
    var hashes = Data()
    /// Tokens per `day|model` counted the way Claude Code's /stats did before
    /// 2.1.354: every line, duplicates included. Compared with `claudeDaily`
    /// to find usage whose transcripts are gone.
    var rawTokens: [String: Int] = [:]
    /// Accounts the transcript names, in order.
    var owners: [OwnerChange] = []
    /// Written by an older version: read again in full while the file exists.
    var isOutdated: Bool?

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
}

/// From `since` on the session belongs to `account`. The transcript doesn't
/// date its owner lines, so this is the first reply after one; nil until
/// there is one.
struct OwnerChange: Codable, Equatable {
    var session: String
    var account: String
    var since: Date?
}

/// Usage in one half hour. Finer than a day, so days follow the time zone
/// the Mac is in now.
struct StoredRow: Codable {
    enum Time: Hashable {
        /// Half hours since 1970.
        case slot(Int)
        /// Day in the time zone of the scan; from caches before version 8
        /// whose transcripts are gone.
        case day(String)
    }

    static let slotLength: TimeInterval = 1800

    var bucket: StatsBucket
    var time: Time
    var model: String
    var source: String?
    var messages = 0
    var tokens = TokenCounts()
    /// The part of `tokens` in prompts longer than each threshold.
    var longPrompts: [Int: TokenCounts] = [:]

    static func slot(of date: Date) -> Int { Int((date.timeIntervalSince1970 / slotLength).rounded(.down)) }

    init(bucket: StatsBucket, time: Time, model: String, source: String?) {
        self.bucket = bucket
        self.time = time
        self.model = model
        self.source = source
    }

    // Tens of thousands of rows: short keys and plain number lists halve the
    // file and the time to read it.
    private enum CodingKeys: String, CodingKey {
        case bucket = "b", slot = "s", day = "d", model = "m", source = "e", messages = "n", tokens = "t", longPrompts = "l"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        bucket = try values.decode(StatsBucket.self, forKey: .bucket)
        if let slot = try values.decodeIfPresent(Int.self, forKey: .slot) {
            time = .slot(slot)
        } else {
            time = .day(try values.decode(String.self, forKey: .day))
        }
        model = try values.decode(String.self, forKey: .model)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        messages = try values.decode(Int.self, forKey: .messages)
        tokens = Self.unpack(try values.decode([Int].self, forKey: .tokens))
        for list in try values.decodeIfPresent([[Int]].self, forKey: .longPrompts) ?? [] where list.count == 6 {
            longPrompts[list[0]] = Self.unpack(Array(list[1...]))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(bucket, forKey: .bucket)
        switch time {
        case let .slot(slot): try values.encode(slot, forKey: .slot)
        case let .day(day): try values.encode(day, forKey: .day)
        }
        try values.encode(model, forKey: .model)
        try values.encodeIfPresent(source, forKey: .source)
        try values.encode(messages, forKey: .messages)
        try values.encode(Self.pack(tokens), forKey: .tokens)
        if !longPrompts.isEmpty {
            try values.encode(longPrompts.sorted { $0.key < $1.key }.map { [$0.key] + Self.pack($0.value) }, forKey: .longPrompts)
        }
    }

    private static func pack(_ tokens: TokenCounts) -> [Int] {
        [tokens.input, tokens.output, tokens.cacheRead, tokens.cacheWrite5m, tokens.cacheWrite1h]
    }

    private static func unpack(_ list: [Int]) -> TokenCounts {
        guard list.count == 5 else { return TokenCounts() }
        return TokenCounts(input: list[0], output: list[1], cacheRead: list[2], cacheWrite5m: list[3], cacheWrite1h: list[4])
    }
}

// MARK: - File

struct StatsCacheFile {
    let directory: URL

    var url: URL { directory.appendingPathComponent("usage.json") }
    /// The state before the last save.
    var previousURL: URL { directory.appendingPathComponent("usage.previous.json") }

    var modified: Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Nil when there is no cache at all.
    func load() -> StatsCache? {
        [url, previousURL].lazy.compactMap { try? Data(contentsOf: $0) }.compactMap(Self.decode).first
    }

    /// A cache this version can't read is kept under another name: a newer
    /// CSwap or a person may still get something out of it.
    func save(_ cache: StatsCache) {
        let manager = FileManager.default
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(cache) else { return }
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let current = try? Data(contentsOf: url) {
            let header = try? Self.decoder.decode(Header.self, from: current)
            let place: URL
            if header?.version == StatsCache.currentVersion {
                place = previousURL
            } else {
                place = directory.appendingPathComponent(header.map { "usage.v\($0.version).json" } ?? "usage.unreadable.json")
            }
            try? manager.removeItem(at: place)
            try? manager.copyItem(at: url, to: place)
        }
        try? data.write(to: url, options: .atomic)
    }

    private struct Header: Decodable { var version: Int }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private static func decode(_ data: Data) -> StatsCache? {
        guard let version = (try? decoder.decode(Header.self, from: data))?.version else { return nil }
        switch version {
        case StatsCache.currentVersion: return try? decoder.decode(StatsCache.self, from: data)
        case 7: return (try? decoder.decode(Version7.self, from: data))?.migrated
        default: return nil
        }
    }

    /// Whole days per row and no owner lines.
    private struct Version7: Decodable {
        struct Row: Decodable {
            var bucket: StatsBucket
            var day: String
            var model: String
            var tokens: TokenCounts
            var messages: Int
            var source: String?
        }

        struct File: Decodable {
            var inode: UInt64
            var offset: UInt64
            var rows: [Row]
            var sessions: [SessionSpan]
            var hashes: Data
            var rawTokens: [String: Int]
        }

        var cutoff: Date?
        var files: [String: File]
        var accountOwners: [String: String]
        var configOwners: [String: String]
        var claudeDaily: [String: Int]

        var migrated: StatsCache {
            var cache = StatsCache()
            cache.cutoff = cutoff
            cache.accountOwners = accountOwners
            cache.configOwners = configOwners
            cache.claudeDaily = claudeDaily
            cache.files = files.mapValues { old in
                var state = TranscriptFileState(inode: old.inode)
                state.offset = old.offset
                state.sessions = old.sessions
                state.hashes = old.hashes
                state.rawTokens = old.rawTokens
                state.isOutdated = true
                state.rows = old.rows.map {
                    var row = StoredRow(bucket: $0.bucket, time: .day($0.day), model: $0.model, source: $0.source)
                    row.messages = $0.messages
                    row.tokens = $0.tokens
                    return row
                }
                return state
            }
            return cache
        }
    }
}
