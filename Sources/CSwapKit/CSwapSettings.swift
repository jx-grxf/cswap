import Foundation

/// Preferences the app and `cswap` share. What only concerns the app's look
/// stays in its own defaults.
public struct CSwapSettings: Codable, Equatable, Sendable {
    /// Move new sessions to another account while the default is full.
    public var switchesAtLimit = true
    public var limits = LimitPolicy()

    public init() {}

    /// A value this version doesn't know or that is missing keeps its default
    /// instead of throwing the other settings away.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switchesAtLimit = (try? values.decode(Bool.self, forKey: .switchesAtLimit)) ?? switchesAtLimit
        limits = (try? values.decode(LimitPolicy.self, forKey: .limits)) ?? limits
    }
}

public struct SettingsStore: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    var url: URL { seats.root.appendingPathComponent(".settings.json") }

    /// False before anything was saved; the app then carries over its old
    /// `autoSwitchDefault` preference.
    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    public func load() -> CSwapSettings {
        (try? SafeFile.decode(CSwapSettings.self, from: url)) ?? CSwapSettings()
    }

    public func update(_ change: (inout CSwapSettings) -> Void) throws {
        try seats.ensureRoot()
        try FileLock(url: seats.lockURL).withLock {
            var settings = try SafeFile.decode(CSwapSettings.self, from: url) ?? CSwapSettings()
            change(&settings)
            try SafeFile.write(JSONEncoder().encode(settings), to: url)
        }
    }
}
