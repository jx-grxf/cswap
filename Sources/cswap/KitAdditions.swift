import CSwapKit
import Foundation

/// The places that change once CSwapKit has the function named in each one.
enum KitAdditions {
    /// `store.seat(startingIn: folder).seat`
    static func seatForCurrentFolder(_ store: SeatStore) -> Seat {
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return FolderBindingStore(seats: store).binding(for: folder).flatMap { store.seat(named: $0.slug) } ?? store.defaultSeat()
    }

    /// `try? LimitEventStore(seats: store).record(hookInput: input, environment: environment)`
    static func recordLimit(_ input: Data, environment: [String: String], store: SeatStore) {
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let session = object["session_id"] as? String, !session.isEmpty else { return }
        let seat = SessionMover(store: store, environment: environment).currentSeat()
        try? LimitEventStore(seats: store).record(
            LimitEvent(sessionID: session, slug: seat.slug, cwd: object["cwd"] as? String, date: Date())
        )
    }
}
