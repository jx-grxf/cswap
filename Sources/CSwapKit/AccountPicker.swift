import Foundation

/// When an account counts as full, and which limits matter for that.
public struct LimitPolicy: Codable, Equatable, Sendable {
    /// Percent used at which new sessions leave an account.
    public var threshold: Double
    /// Display name of a model whose own weekly limit counts too (`Fable`).
    /// Nil looks only at the 5-hour and weekly limits.
    public var model: String?

    public init(threshold: Double = 99, model: String? = nil) {
        self.threshold = threshold
        self.model = model
    }
}

/// The only place that decides which account has room.
public enum AccountPicker {
    /// Percent left in the fullest limit that counts, nil without a reading.
    public static func headroom(_ usage: UsageSnapshot?, policy: LimitPolicy = LimitPolicy()) -> Double? {
        guard let room = usage?.headroom else { return nil }
        guard let model = policy.model,
              let scoped = usage?.scoped.first(where: { $0.name.caseInsensitiveCompare(model) == .orderedSame })
        else { return room }
        return min(room, 100 - scoped.window.currentUtilization)
    }

    public static func isExhausted(_ usage: UsageSnapshot?, policy: LimitPolicy = LimitPolicy()) -> Bool {
        headroom(usage, policy: policy).map { $0 <= 100 - policy.threshold } ?? false
    }

    /// When a full account has room again: once the last of its full limits
    /// has reset. Nil when it isn't full or a reset time is missing.
    public static func roomReturns(_ usage: UsageSnapshot?, policy: LimitPolicy = LimitPolicy()) -> Date? {
        guard let usage, isExhausted(usage, policy: policy) else { return nil }
        var windows = [usage.fiveHour, usage.sevenDay].compactMap { $0 }
        if let model = policy.model {
            windows += usage.scoped.filter { $0.name.caseInsensitiveCompare(model) == .orderedSame }.map(\.window)
        }
        let resets = windows.filter { $0.currentUtilization >= policy.threshold }.map(\.resetsAt)
        return resets.contains(nil) ? nil : resets.compactMap { $0 }.max()
    }

    /// The logged-in account with the most room. `current` and accounts that
    /// share its login are skipped.
    public static func best(
        among accounts: [Account], usage: [String: UsageSnapshot],
        otherThan current: Account? = nil, policy: LimitPolicy = LimitPolicy()
    ) -> Account? {
        accounts
            .filter { $0.isLoggedIn && $0.id != current?.id && !(current?.sharesLogin(with: $0) ?? false) }
            .compactMap { account in headroom(usage[account.id], policy: policy).map { (account, $0) } }
            .filter { !isExhausted(usage[$0.0.id], policy: policy) }
            .max { $0.1 < $1.1 }?.0
    }
}
