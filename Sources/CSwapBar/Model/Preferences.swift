import Foundation
import Observation

/// What only concerns the app's look. Preferences `cswap` shares are in
/// `CSwapSettings`.
@MainActor
@Observable
final class Preferences {
    /// Masks addresses, account and session names for screenshots.
    var hidesPrivateData: Bool { didSet { defaults.set(hidesPrivateData, forKey: Key.hidesPrivateData) } }
    var showsDesktop: Bool { didSet { defaults.set(showsDesktop, forKey: Key.showsDesktop) } }
    var refreshMinutes: Int { didSet { defaults.set(refreshMinutes, forKey: Key.refreshMinutes) } }
    var menuBarShowsUsage: Bool { didSet { defaults.set(menuBarShowsUsage, forKey: Key.menuBarShowsUsage) } }
    var menuBarShowsAccount: Bool { didSet { defaults.set(menuBarShowsAccount, forKey: Key.menuBarShowsAccount) } }
    var notifiesAtLimit: Bool { didSet { defaults.set(notifiesAtLimit, forKey: Key.notifiesAtLimit) } }

    static let refreshChoices = [3, 5, 10, 15, 30]

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let hidesPrivateData = "hidesPrivateData"
        static let showsDesktop = "showsClaudeDesktop"
        static let refreshMinutes = "refreshIntervalMinutes"
        static let menuBarShowsUsage = "menuBarShowsUsage"
        static let menuBarShowsAccount = "menuBarShowsAccount"
        static let notifiesAtLimit = "notifiesAtLimit"
        static let legacyAutoSwitch = "autoSwitchDefault"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        hidesPrivateData = flag(Key.hidesPrivateData, false)
        showsDesktop = flag(Key.showsDesktop, true)
        menuBarShowsUsage = flag(Key.menuBarShowsUsage, true)
        menuBarShowsAccount = flag(Key.menuBarShowsAccount, false)
        notifiesAtLimit = flag(Key.notifiesAtLimit, false)
        refreshMinutes = defaults.object(forKey: Key.refreshMinutes) as? Int ?? 5
    }

    /// The switch at the limit was an app-only preference before `cswap`
    /// shared it. Returned once, then forgotten.
    func takeLegacyAutoSwitch() -> Bool? {
        defer { defaults.removeObject(forKey: Key.legacyAutoSwitch) }
        return defaults.object(forKey: Key.legacyAutoSwitch) as? Bool
    }
}
