import CSwapKit
import Foundation
import Observation

/// One account with its numbers. An object of its own, so a new reading or a
/// session that turns busy redraws this account's row and no other.
@MainActor
@Observable
final class AccountItem: Identifiable {
    nonisolated let id: String
    var account: Account
    var usage: UsageSnapshot?
    var problem: UsageProblem?

    init(_ account: Account, usage: UsageSnapshot? = nil) {
        id = account.id
        self.account = account
        self.usage = usage
    }
}

/// What a row says about its account besides the numbers.
enum AccountStatus: Equatable {
    case ready
    case loading
    case notLoggedIn
    case loginExpired
    /// A limit that counts is used up.
    case full(limit: String, until: Date?)
    /// Nothing uses the account, so its numbers are from `since`.
    case idle(since: Date?)
    case rateLimited(since: Date?)
    case offline(since: Date?)

    init(account: Account, usage: UsageSnapshot?, problem: UsageProblem?, policy: LimitPolicy) {
        guard account.isLoggedIn, problem != .notLoggedIn else { self = .notLoggedIn; return }
        if problem == .unauthorized { self = .loginExpired; return }
        if AccountPicker.isExhausted(usage, policy: policy) {
            let blocking = Self.windows(usage, policy: policy).filter { $0.window.currentUtilization >= policy.threshold }
            // Room comes back once the last full window has reset.
            let last = blocking.max { ($0.window.resetsAt ?? .distantPast) < ($1.window.resetsAt ?? .distantPast) }
            self = .full(limit: last?.name ?? "limit", until: AccountPicker.roomReturns(usage, policy: policy))
            return
        }
        switch problem {
        case .idle: self = .idle(since: usage?.fetchedAt)
        case .rateLimited: self = .rateLimited(since: usage?.fetchedAt)
        case .network: self = .offline(since: usage?.fetchedAt)
        default: self = usage == nil ? .loading : .ready
        }
    }

    private static func windows(_ usage: UsageSnapshot?, policy: LimitPolicy) -> [(name: String, window: UsageWindow)] {
        var windows: [(String, UsageWindow)] = []
        if let five = usage?.fiveHour { windows.append(("5-hour limit", five)) }
        if let seven = usage?.sevenDay { windows.append(("weekly limit", seven)) }
        for scoped in usage?.scoped ?? [] where policy.counts(scoped) {
            windows.append(("\(scoped.name) limit", scoped.window))
        }
        return windows
    }

    var needsLogin: Bool { self == .notLoggedIn || self == .loginExpired }
}

extension LimitPolicy {
    func counts(_ scoped: ScopedUsage) -> Bool {
        model.map { scoped.name.caseInsensitiveCompare($0) == .orderedSame } ?? false
    }
}

enum Remaining {
    /// `2d 5h`, `2h 10m`, `37m`; nil once `date` has passed.
    static func text(until date: Date?) -> String? {
        guard let date else { return nil }
        let minutes = Int((date.timeIntervalSinceNow / 60).rounded(.up))
        guard minutes > 0 else { return nil }
        if minutes >= 1440 { return pair(minutes / 1440, "d", minutes % 1440 / 60, "h") }
        if minutes >= 60 { return pair(minutes / 60, "h", minutes % 60, "m") }
        return "\(minutes)m"
    }

    private static func pair(_ large: Int, _ unit: String, _ small: Int, _ smallUnit: String) -> String {
        small == 0 ? "\(large)\(unit)" : "\(large)\(unit) \(small)\(smallUnit)"
    }

    /// `just now`, `4m ago`, `3h ago`, `2d ago`.
    static func age(of date: Date) -> String {
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "just now"
        case ..<60: return "\(minutes)m ago"
        case ..<1440: return "\(minutes / 60)h ago"
        default: return "\(minutes / 1440)d ago"
        }
    }
}
