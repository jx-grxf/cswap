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
        ((try? SafeFile.decode([FolderBinding].self, from: url)) ?? []).sorted { $0.path < $1.path }
    }

    /// Replaces an existing binding of the same folder.
    public func bind(_ folder: URL, to slug: String) throws {
        let path = Self.canonical(folder)
        try update { $0.filter { $0.path != path } + [FolderBinding(path: path, slug: slug)] }
    }

    public func unbind(_ folder: URL) throws {
        let path = Self.canonical(folder)
        try update { $0.filter { $0.path != path } }
    }

    /// A new account with the name of a removed one must not inherit its folders.
    func unbindAll(of slug: String) throws {
        guard all().contains(where: { $0.slug == slug }) else { return }
        try update { $0.filter { $0.slug != slug } }
    }

    /// The binding of the closest folder that has one.
    public func binding(for folder: URL) -> FolderBinding? {
        let bindings = all()
        guard !bindings.isEmpty else { return nil }
        let path = Self.canonical(folder)
        return bindings
            .filter { path == $0.path || path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    /// The path as it is on disk: links resolved and, on a case-insensitive
    /// volume, spelled the way the folder is. The part of it that no longer
    /// exists is kept as given, so a deleted folder can still be unbound.
    static func canonical(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let real = realpath(existing.path, nil) {
                defer { free(real) }
                return missing.reversed().reduce(String(cString: real)) { ($0 as NSString).appendingPathComponent($1) }
            }
            guard existing.path != "/" else { return url.standardizedFileURL.path }
            missing.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
    }

    private func update(_ change: ([FolderBinding]) -> [FolderBinding]) throws {
        try seats.ensureRoot()
        try FileLock(url: seats.lockURL).withLock {
            let current = try SafeFile.decode([FolderBinding].self, from: url) ?? []
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .prettyPrinted]
            try SafeFile.write(encoder.encode(change(current).sorted { $0.path < $1.path }), to: url)
        }
    }
}
