import Foundation

/// Reads and writes files that belong to the user or are shared with another
/// process: a missing file is not the same as one that can't be read, and
/// only the first may be created from scratch.
public enum SafeFile {
    public struct Unreadable: LocalizedError {
        public let path: String

        public var errorDescription: String? {
            "Couldn't read \(path), so it was left unchanged. Check the file and its permissions."
        }
    }

    /// Nil when nothing exists at `url`.
    public static func read(_ url: URL) throws -> Data? {
        let file = target(of: url)
        guard exists(file) else { return nil }
        guard let data = try? Data(contentsOf: file) else { throw Unreadable(path: url.path) }
        return data
    }

    /// Nil when nothing exists at `url`.
    static func readObject(_ url: URL) throws -> [String: Any]? {
        guard let data = try read(url) else { return nil }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Unreadable(path: url.path)
        }
        return object
    }

    /// Nil when nothing exists at `url`.
    static func decode<T: Decodable>(_ type: T.Type, from url: URL, decoder: JSONDecoder = JSONDecoder()) throws -> T? {
        guard let data = try read(url) else { return nil }
        do { return try decoder.decode(type, from: data) } catch { throw Unreadable(path: url.path) }
    }

    /// Replaces the contents in one step. Writes to the file a symlink points
    /// at, so a dotfile stays a link, and keeps the file's permissions.
    static func write(_ data: Data, to url: URL, permissions: Int? = nil) throws {
        let file = target(of: url)
        let manager = FileManager.default
        let current = (try? manager.attributesOfItem(atPath: file.path))?[.posixPermissions]
        try data.write(to: file, options: .atomic)
        if let mode = current ?? permissions {
            try? manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
    }

    /// Copies the file to `directory` unless a copy is there already: the
    /// first one is the state before CSwap touched it. Returns the new copy.
    @discardableResult
    static func backUp(_ url: URL, in directory: URL) throws -> URL? {
        guard let data = try read(url) else { return nil }
        let copy = directory.appendingPathComponent(url.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: copy.path) else { return nil }
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try data.write(to: copy, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
        return copy
    }

    /// Follows links by hand: `resolvingSymlinksInPath` gives up on a link
    /// whose target doesn't exist yet.
    static func target(of url: URL) -> URL {
        var current = url
        for _ in 0..<32 {
            guard let next = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { break }
            current = URL(fileURLWithPath: next, relativeTo: current.deletingLastPathComponent()).absoluteURL.standardizedFileURL
        }
        return current
    }

    /// True for anything that has a name there, also when it can't be opened.
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 || errno != ENOENT && errno != ENOTDIR
    }
}

/// Serializes read-modify-write of a file between the app and `cswap`. The
/// kernel drops the lock with the process, so it can't go stale.
struct FileLock {
    let url: URL

    /// Runs `body` even when the lock can't be had: a full disk or a
    /// read-only folder must not block reading.
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { if descriptor >= 0 { close(descriptor) } }
        if descriptor >= 0 {
            while flock(descriptor, LOCK_EX) == -1 && errno == EINTR {}
        }
        return try body()
    }
}
