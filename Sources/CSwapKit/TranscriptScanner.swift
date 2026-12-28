import Foundation

/// One model reply, counted once however many lines it takes.
struct TranscriptReply {
    var hash: UInt64
    var session: String
    var date: Date
    var model: String
    var tokens: TokenCounts
    var source: String?
}

struct TranscriptPart {
    /// Position behind the last complete line that was read.
    var offset: UInt64
    var replies: [TranscriptReply] = []
    /// Tokens of every line, per half hour and model.
    var rawTokens: [RawKey: Int] = [:]
    var owners: [OwnerChange] = []

    struct RawKey: Hashable {
        var slot: Int
        var model: String
    }
}

struct ScanJob {
    enum Mode {
        /// Reads what was added since the last scan.
        case append
        /// The file only grew since an older version of CSwap read it, so
        /// everything counted from it is in there again.
        case replace
        /// The file was rewritten: what it no longer holds stays counted.
        case keep
    }

    var path: String
    var inode: UInt64
    var start: UInt64
    var mode: Mode
    /// Set when the transcripts sit in a seat's own, unshared `projects/`.
    var owner: String?
}

enum TranscriptScanner {
    /// More would only wait for the disk, and each holds a few megabytes.
    private static let workers = 6

    static func jobs(seats: SeatStore, seatList: [Seat], cache: StatsCache) -> [ScanJob] {
        let shared = SafeFile.target(of: seats.mainSeat.configDir.appendingPathComponent("projects")).resolvingSymlinksInPath()
        var roots: [(URL, String?)] = [(shared, nil)]
        for seat in seatList where !seat.isMain {
            let own = seat.configDir.appendingPathComponent("projects").resolvingSymlinksInPath()
            if own.path != shared.path { roots.append((own, seat.slug)) }
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        var jobs: [ScanJob] = []
        for (root, owner) in roots {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { continue }
            for case let url as URL in files where url.pathExtension == "jsonl" {
                var info = stat()
                guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                var job = ScanJob(path: url.path, inode: UInt64(info.st_ino), start: 0, mode: .append, owner: owner)
                if let state = cache.files[url.path] {
                    let size = UInt64(info.st_size)
                    if state.inode != job.inode || size < state.offset {
                        job.mode = .keep
                    } else if state.isOutdated == true {
                        job.mode = .replace
                    } else if size == state.offset {
                        continue
                    } else {
                        job.start = state.offset
                    }
                }
                jobs.append(job)
            }
        }
        return jobs.sorted { $0.path < $1.path }
    }

    /// Nil where a transcript couldn't be read.
    static func read(_ jobs: [ScanJob]) -> [TranscriptPart?] {
        let results = Locked([TranscriptPart?](repeating: nil, count: jobs.count))
        let next = Locked(0)
        DispatchQueue.concurrentPerform(iterations: min(workers, jobs.count)) { _ in
            while true {
                let index = next.withLock { value -> Int in
                    defer { value += 1 }
                    return value
                }
                guard index < jobs.count else { return }
                let part = autoreleasepool { TranscriptParser.parse(path: jobs[index].path, from: jobs[index].start) }
                results.withLock { $0[index] = part }
            }
        }
        return results.withLock { $0 }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
    }
}

/// Reads a file line by line in chunks: single transcripts reach hundreds of
/// megabytes, single lines tens.
struct LineReader {
    private static let chunk = 1 << 20

    /// Calls `body` with each complete line, without its newline, and returns
    /// the position behind the last one. Nil when the file can't be read.
    static func read(path: String, from offset: UInt64, _ body: (UnsafeRawBufferPointer) -> Void) -> UInt64? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var capacity = chunk
        var buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 1)
        defer { buffer.deallocate() }
        var filled = 0
        var position = offset
        while true {
            if filled == capacity {
                let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 2, alignment: 1)
                larger.copyMemory(from: buffer, byteCount: filled)
                buffer.deallocate()
                buffer = larger
                capacity *= 2
            }
            let count = pread(descriptor, buffer + filled, capacity - filled, off_t(position) + off_t(filled))
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return position }

            // Only the new bytes can hold a newline.
            var search = filled
            filled += count
            var lineStart = 0
            autoreleasepool {
                while let newline = memchr(buffer + search, 0x0A, filled - search) {
                    let end = newline - UnsafeRawPointer(buffer)
                    body(UnsafeRawBufferPointer(start: buffer + lineStart, count: end - lineStart))
                    lineStart = end + 1
                    search = lineStart
                }
            }
            if lineStart > 0 {
                filled -= lineStart
                memmove(buffer, buffer + lineStart, filled)
                position += UInt64(lineStart)
            }
        }
    }
}

private func - (lhs: UnsafeMutableRawPointer, rhs: UnsafeRawPointer) -> Int { UnsafeRawPointer(lhs) - rhs }

enum TranscriptParser {
    private struct Line: Decodable {
        var type: String?
        var timestamp: String?
        var sessionId: String?
        var requestId: String?
        var uuid: String?
        var entrypoint: String?
        var accountUuid: String?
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
    private static let ownerMarker = Array(#""type":"session-owner""#.utf8)

    static func parse(path: String, from offset: UInt64) -> TranscriptPart? {
        let decoder = JSONDecoder()
        var part = TranscriptPart(offset: offset)
        var positions: [UInt64: Int] = [:]
        // A session has a handful of models and one id; share the strings.
        var known: [String: String] = [:]
        func shared(_ text: String) -> String {
            if let same = known[text] { return same }
            known[text] = text
            return text
        }

        let end = LineReader.read(path: path, from: offset) { line in
            // Owner lines are short; don't search every pasted file for them.
            if line.count < 1024, contains(line, ownerMarker) {
                guard let entry = try? decoder.decode(Line.self, from: data(line)), entry.type == "session-owner",
                      let session = entry.sessionId, let account = entry.accountUuid,
                      part.owners.last.map({ $0.account != account || $0.session != session }) ?? true else { return }
                part.owners.append(OwnerChange(session: session, account: account))
                return
            }
            guard contains(line, assistantMarker), contains(line, usageMarker),
                  let entry = try? decoder.decode(Line.self, from: data(line)),
                  entry.type == "assistant",
                  let message = entry.message, let usage = message.usage,
                  let session = entry.sessionId,
                  let stamp = entry.timestamp, let date = Timestamp.parse(stamp)
            else { return }
            let model = shared(message.model ?? "unknown")
            if model == "<synthetic>" { return }
            if let last = part.owners.indices.last, part.owners[last].since == nil { part.owners[last].since = date }

            let write = usage.cache_creation_input_tokens ?? 0
            let write1h = min(usage.cache_creation?.ephemeral_1h_input_tokens ?? 0, write)
            let tokens = TokenCounts(
                input: usage.input_tokens ?? 0,
                output: usage.output_tokens ?? 0,
                cacheRead: usage.cache_read_input_tokens ?? 0,
                cacheWrite5m: write - write1h,
                cacheWrite1h: write1h
            )
            part.rawTokens[.init(slot: StoredRow.slot(of: date), model: model), default: 0] += tokens.total

            let identity = message.id.map { "\($0)|\(entry.requestId ?? "")" } ?? entry.uuid ?? "\(path)|\(stamp)"
            let hash = fnv1a(identity)
            if let position = positions[hash] {
                // The first line of a reply can be written before its output is counted.
                if tokens.total > part.replies[position].tokens.total { part.replies[position].tokens = tokens }
                return
            }
            positions[hash] = part.replies.count
            part.replies.append(TranscriptReply(
                hash: hash, session: shared(session), date: date, model: model, tokens: tokens, source: entry.entrypoint.map(shared)
            ))
        }
        guard let end else { return nil }
        part.offset = end
        return part
    }

    private static func data(_ line: UnsafeRawBufferPointer) -> Data {
        guard let base = line.baseAddress else { return Data() }
        return Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
    }

    private static func contains(_ haystack: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        memmem(haystack.baseAddress, haystack.count, needle, needle.count) != nil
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
