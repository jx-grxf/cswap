import Foundation

/// A session that stopped because its account hit a limit.
public struct LimitEvent: Codable, Hashable, Identifiable, Sendable {
    public var sessionID: String
    public var slug: String
    public var cwd: String?
    public var date: Date
    public var id: String { sessionID }

    public init(sessionID: String, slug: String, cwd: String?, date: Date) {
        self.sessionID = sessionID
        self.slug = slug
        self.cwd = cwd
        self.date = date
    }
}

/// Written by the Claude Code hook (`cswap hook limit`), read by app and CLI.
public struct LimitEventStore: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    var directory: URL { seats.root.appendingPathComponent(".limits") }

    /// Newest first. Only sessions that still run and have not gone on.
    public func pending() -> [LimitEvent] { [] }
    public func record(_ event: LimitEvent) throws {}
    public func dismiss(_ sessionID: String) throws {}
}

/// The hook in the shared `settings.json`. Off until the user turns it on.
public struct LimitHook: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    public var isInstalled: Bool { false }
    public func install(cliPath: String) throws {}
    /// Removes exactly the entry `install` added.
    public func uninstall() throws {}
}
