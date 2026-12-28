import Foundation

/// `claude` started in `path` or below it uses the account `slug`.
public struct FolderBinding: Codable, Hashable, Identifiable, Sendable {
    public var path: String
    public var slug: String
    public var id: String { path }

    public init(path: String, slug: String) {
        self.path = path
        self.slug = slug
    }
}

public struct FolderBindingStore: Sendable {
    public let seats: SeatStore
    public init(seats: SeatStore = SeatStore()) { self.seats = seats }

    var url: URL { seats.root.appendingPathComponent(".folders.json") }

    /// Sorted by path.
    public func all() -> [FolderBinding] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return ((try? JSONDecoder().decode([FolderBinding].self, from: data)) ?? []).sorted { $0.path < $1.path }
    }

    /// Replaces an existing binding of the same folder.
    public func bind(_ folder: URL, to slug: String) throws {
        let path = Self.canonical(folder)
        try save(all().filter { $0.path != path } + [FolderBinding(path: path, slug: slug)])
    }

    public func unbind(_ folder: URL) throws {
        let path = Self.canonical(folder)
        try save(all().filter { $0.path != path })
    }

    /// The binding of the closest folder that has one.
    public func binding(for folder: URL) -> FolderBinding? {
        let path = Self.canonical(folder)
        return all()
            .filter { path == $0.path || path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    static func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private func save(_ bindings: [FolderBinding]) throws {
        try seats.ensureRoot()
        try JSONEncoder().encode(bindings).write(to: url, options: .atomic)
    }
}
