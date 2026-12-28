import Foundation
import Observation

/// Feedback on the last action, shown above the menu's footer.
@MainActor
@Observable
final class Notices {
    struct Notice: Equatable {
        var text: String
        var isError: Bool
    }

    private(set) var current: Notice?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    /// Confirmations clear themselves; errors stay until they are dismissed.
    func confirm(_ text: String) {
        show(Notice(text: text, isError: false))
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }

    func fail(_ text: String) {
        show(Notice(text: text, isError: true))
    }

    func clear() {
        expiry?.cancel()
        current = nil
    }

    private func show(_ notice: Notice) {
        expiry?.cancel()
        current = notice
    }
}
