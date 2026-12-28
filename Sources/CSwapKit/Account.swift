import Foundation

/// What the app and the dashboard show for one seat.
public struct Account: Identifiable, Equatable, Sendable {
    public let seat: Seat
    public var email: String?
    public var organizationName: String?
    public var planLabel: String?
    public var isLoggedIn: Bool
    /// claude.ai account id from `.claude.json`, kept so matching Claude
    /// Desktop profiles doesn't parse that file again.
    public var accountUUID: String?
    public var sessions: [RunningSession]
    /// Claude Desktop profile logged in to this account, or the one CSwap
    /// created for it that is still waiting for its login.
    public var desktop: DesktopProfile?
    /// The profile is logged in to a claude.ai account no seat uses.
    public var desktopHasForeignLogin = false

    public init(
        seat: Seat, email: String? = nil, organizationName: String? = nil, planLabel: String? = nil,
        isLoggedIn: Bool, accountUUID: String? = nil, sessions: [RunningSession] = []
    ) {
        self.seat = seat
        self.email = email
        self.organizationName = organizationName
        self.planLabel = planLabel
        self.isLoggedIn = isLoggedIn
        self.accountUUID = accountUUID
        self.sessions = sessions
    }

    public var id: String { seat.slug }
    public var title: String { seat.slug }

    /// Both are logged in to the same claude.ai account, so they share limits.
    public func sharesLogin(with other: Account) -> Bool {
        guard let email, let theirs = other.email else { return false }
        return email.caseInsensitiveCompare(theirs) == .orderedSame
    }
}
