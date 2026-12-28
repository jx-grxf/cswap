import AppKit
import Observation

/// Ticks at every full minute. Limits reset and countdowns run on while no
/// number changes, so whatever shows them reads `now`.
@MainActor
@Observable
final class MinuteClock {
    private(set) var now = Date()
    @ObservationIgnored private var ticking: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    func start() {
        guard ticking == nil else { return }
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                let rest = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(rest + 0.05))
                self?.now = Date()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.now = Date() }
        }
    }
}
