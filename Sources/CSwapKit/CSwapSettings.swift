import Foundation

/// Preferences the app and `cswap` share. What only concerns the app's look
/// stays in its own defaults.
public struct CSwapSettings: Codable, Equatable, Sendable {
    /// Move new sessions to another account while the default is full.
    public var switchesAtLimit = true
    public var limits = LimitPolicy()

    public init() {}
}

public struct SettingsStore: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    var url: URL { seats.root.appendingPathComponent(".settings.json") }

    /// False before anything was saved; the app then carries over its old
    /// `autoSwitchDefault` preference.
    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    public func load() -> CSwapSettings {
        guard let data = try? Data(contentsOf: url) else { return CSwapSettings() }
        return (try? JSONDecoder().decode(CSwapSettings.self, from: data)) ?? CSwapSettings()
    }

    public func update(_ change: (inout CSwapSettings) -> Void) throws {
        var settings = load()
        change(&settings)
        try seats.ensureRoot()
        try JSONEncoder().encode(settings).write(to: url, options: .atomic)
    }
}
