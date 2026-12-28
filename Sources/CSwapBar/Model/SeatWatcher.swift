import CoreServices
import Foundation

/// Watches the folders `cswap` and Claude Code write to, so the menu follows
/// `cswap use`, logins, new accounts and starting or ending sessions within
/// a second instead of on the next timer tick.
/// Used from the main thread, except for `createFolders()` before the start.
final class SeatWatcher: @unchecked Sendable {
    enum Change: Hashable {
        /// Only session records changed: cheap to pick up.
        case sessions
        /// Usage numbers fetched by `cswap`.
        case usage
        /// Default account or the list of accounts changed.
        case seats
        /// One account's login or profile changed.
        case seat(String)
        /// A session stopped at a limit, or went on.
        case limits
        case settings
        case folders
    }

    private var stream: FSEventStreamRef?
    private let folders: [URL]
    private let root: URL
    private let usageFile: URL
    /// Paths as FSEvents reports them, with every symlink resolved.
    private var resolvedRoot = ""
    private var resolvedUsagePath = ""
    private let onChange: (Set<Change>) -> Void
    private var pending = Set<Change>()
    private var flushScheduled = false

    init(root: URL, mainConfig: URL, usageFile: URL, onChange: @escaping (Set<Change>) -> Void) {
        self.root = root
        self.usageFile = usageFile
        self.onChange = onChange
        folders = [root, mainConfig.appendingPathComponent("sessions"), usageFile.deletingLastPathComponent()]
    }

    deinit { stop() }

    /// FSEvents only watches folders that exist. Call off the main thread,
    /// before `start()`.
    func createFolders() {
        for folder in folders {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        resolvedRoot = Self.resolved(root)
        resolvedUsagePath = Self.resolved(usageFile.deletingLastPathComponent()) + "/" + usageFile.lastPathComponent
    }

    private static func resolved(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }

    func start() {
        stop()
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<SeatWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            watcher.record(paths.prefix(count))
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, folders.map(\.path) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// Seat folders also hold prompt history, caches and debug logs that
    /// change constantly; only the files the menu shows count.
    private func classify(_ path: String) -> Change? {
        if path == resolvedUsagePath { return .usage }
        if path.contains("/sessions/") || path.hasSuffix("/sessions") { return .sessions }
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        if path.hasPrefix(resolvedRoot + "/.limits") { return .limits }
        if parent == resolvedRoot {
            switch name {
            case ".default", ".preferred": return .seats
            case ".settings.json": return .settings
            case ".folders.json": return .folders
            default: if !name.hasPrefix(".") { return .seats }
            }
        }
        if name == ".claude.json" || name == ".credentials.json" {
            // Claude Code rewrites an account's .claude.json many times an hour.
            if (parent as NSString).deletingLastPathComponent == resolvedRoot {
                return .seat((parent as NSString).lastPathComponent)
            }
            return .seats
        }
        return nil
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func record<S: Sequence>(_ paths: S) where S.Element == String {
        for path in paths {
            if let change = classify(path) { pending.insert(change) }
        }
        // Claude Code rewrites session records on every status change;
        // collect a burst into one update.
        guard !pending.isEmpty, !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let changes = self.pending
            self.pending.removeAll()
            self.flushScheduled = false
            self.onChange(changes)
        }
    }
}
