import CSwapKit
import Foundation
import Observation

/// What happens at a limit: the settings app and `cswap` share, the hook in
/// Claude Code's settings and the sessions that stopped.
@MainActor
@Observable
final class LimitsModel {
    private(set) var settings = CSwapSettings()
    private(set) var isHookInstalled = false
    private(set) var isChangingHook = false
    /// Sessions waiting at their limit, newest first.
    private(set) var pending: [LimitEvent] = []

    @ObservationIgnored private let seats: SeatStore

    init(seats: SeatStore) {
        self.seats = seats
    }

    var policy: LimitPolicy { settings.limits }

    func load(legacyAutoSwitch: Bool? = nil) async {
        let store = SettingsStore(seats: seats)
        let (loaded, hook) = await offMain { [seats] in
            if let legacyAutoSwitch, !store.exists {
                try? store.update { $0.switchesAtLimit = legacyAutoSwitch }
            }
            return (store.load(), LimitHook(seats: seats).isInstalled)
        }
        if loaded != settings { settings = loaded }
        if hook != isHookInstalled { isHookInstalled = hook }
    }

    func update(_ change: @escaping @Sendable (inout CSwapSettings) -> Void) async throws {
        // Shown at once so a slider or switch does not lag behind the file.
        change(&settings)
        let store = SettingsStore(seats: seats)
        do {
            try await offMain { try store.update(change) }
        } catch {
            settings = await offMain { store.load() }
            throw error
        }
    }

    func setHook(_ enabled: Bool, cliPath: String) async throws {
        isChangingHook = true
        defer { isChangingHook = false }
        let hook = LimitHook(seats: seats)
        isHookInstalled = try await offMain {
            if enabled { try hook.install(cliPath: cliPath) } else { try hook.uninstall() }
            return hook.isInstalled
        }
    }

    func loadPending() async {
        let store = LimitEventStore(seats: seats)
        let events = await offMain { store.pending() }
        if events != pending { pending = events }
    }

    func dismiss(_ event: LimitEvent) async throws {
        pending.removeAll { $0.id == event.id }
        let store = LimitEventStore(seats: seats)
        try await offMain { try store.dismiss(event.sessionID) }
    }
}
