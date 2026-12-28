import CSwapKit
import Foundation
import Observation

@MainActor
@Observable
final class FoldersModel {
    struct Row: Identifiable, Equatable {
        var binding: FolderBinding
        var exists: Bool
        var id: String { binding.path }
    }

    private(set) var rows: [Row] = []

    @ObservationIgnored private let seats: SeatStore

    init(seats: SeatStore) {
        self.seats = seats
    }

    func load() async {
        let store = FolderBindingStore(seats: seats)
        let loaded = await offMain {
            store.all().map { Row(binding: $0, exists: FileManager.default.fileExists(atPath: $0.path)) }
        }
        if loaded != rows { rows = loaded }
    }

    func bind(_ folder: URL, to slug: String) async throws {
        let store = FolderBindingStore(seats: seats)
        defer { Task { await load() } }
        try await offMain { try store.bind(folder, to: slug) }
    }

    func unbind(_ path: String) async throws {
        let store = FolderBindingStore(seats: seats)
        defer { Task { await load() } }
        try await offMain { try store.unbind(URL(fileURLWithPath: path)) }
    }

    func unbindAll(of slug: String) async throws {
        for row in rows where row.binding.slug == slug { try await unbind(row.binding.path) }
    }
}
