import Foundation

/// A session that stopped because its account hit a limit.
public struct LimitEvent: Codable, Hashable, Identifiable, Sendable {
    public var sessionID: String
    public var slug: String
    public var cwd: String?
    public var date: Date
    /// Where to see whether the session went on.
    var transcriptPath: String?
    public var id: String { sessionID }

    public init(sessionID: String, slug: String, cwd: String?, date: Date) {
        self.sessionID = sessionID
        self.slug = slug
        self.cwd = cwd
        self.date = date
    }
}

/// Written by the Claude Code hook (`cswap hook limit`), read by app and CLI.
/// One file per session, so two sessions stopping at once can't collide.
public struct LimitEventStore: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    var directory: URL { seats.root.appendingPathComponent(".limits") }

    /// Newest first. Only sessions that still run and have not gone on.
    public func pending() -> [LimitEvent] {
        let events = stored()
        guard !events.isEmpty else { return [] }
        let running = Dictionary(
            seats.seats().flatMap(seats.runningSessions(of:)).map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return events
            .filter { event in running[event.sessionID].map { Self.isWaiting(event, in: $0) } ?? false }
            .sorted { $0.date > $1.date }
    }

    public func record(_ event: LimitEvent) throws {
        guard SessionID.isValid(event.sessionID) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(event).write(to: file(event.sessionID), options: .atomic)
        for old in stored() where event.date.timeIntervalSince(old.date) > 7 * 24 * 3600 { try? dismiss(old.sessionID) }
    }

    /// Records a `StopFailure` event as Claude Code hands it to its hook.
    /// Anything that isn't a limit of an account CSwap can move is ignored:
    /// other errors, subagents (their session reports itself) and Claude
    /// Desktop, which runs under a login of its own.
    @discardableResult
    public func record(hookInput: Data, environment: [String: String]) throws -> Bool {
        struct Input: Decodable {
            var session_id: String?
            var transcript_path: String?
            var cwd: String?
            var hook_event_name: String?
            var error: String?
            var agent_id: String?
        }
        guard let input = try? JSONDecoder().decode(Input.self, from: hookInput),
              input.hook_event_name == LimitHook.event, input.error == LimitHook.matcher, input.agent_id == nil,
              let session = input.session_id, SessionID.isValid(session),
              environment["CLAUDE_CODE_ENTRYPOINT"] != "claude-desktop" else { return false }
        let seat = SessionMover(store: seats, environment: environment).currentSeat()
        var event = LimitEvent(sessionID: session, slug: seat.slug, cwd: input.cwd, date: Date())
        event.transcriptPath = input.transcript_path
        try record(event)
        return true
    }

    public func dismiss(_ sessionID: String) throws {
        guard SessionID.isValid(sessionID), FileManager.default.fileExists(atPath: file(sessionID).path) else { return }
        try FileManager.default.removeItem(at: file(sessionID))
    }

    private func file(_ sessionID: String) -> URL { directory.appendingPathComponent(sessionID + ".json") }

    private func stored() -> [LimitEvent] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(LimitEvent.self, from: $0) } }
    }

    private static func isWaiting(_ event: LimitEvent, in session: RunningSession) -> Bool {
        // Moved to another account, working again, or asked something new.
        guard session.seatSlug == event.slug, !session.isBusy,
              (session.promptedAt ?? 0) / 1000 <= event.date.timeIntervalSince1970 else { return false }
        return !hasReply(after: event.date, in: event.transcriptPath)
    }

    /// Claude Code can also go on by itself once the limit resets. The error
    /// message is a reply too, from the model `<synthetic>`.
    private static func hasReply(after date: Date, in path: String?) -> Bool {
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 512 * 1024 ? size - 512 * 1024 : 0)
        guard let tail = try? handle.readToEnd() else { return false }
        struct Line: Decodable {
            struct Message: Decodable { var model: String? }
            var type: String?
            var timestamp: String?
            var message: Message?
        }
        for line in tail.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let entry = try? JSONDecoder().decode(Line.self, from: line),
                  entry.type == "assistant", entry.message?.model != "<synthetic>",
                  let written = entry.timestamp.flatMap(Timestamp.parse) else { continue }
            return written > date
        }
        return false
    }
}
