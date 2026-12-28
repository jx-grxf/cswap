import CryptoKit
import Foundation

// Links what every seat shares and fills in MCP servers and project trust.
extension SeatStore {
    public struct SyncReport: Sendable {
        public var linked: [String] = []
        /// Shared items the seat already has as a real file or folder; left
        /// alone so nothing is ever deleted.
        public var conflicts: [String] = []
        public var updatedConfig = false
    }

    /// Links new shared items from `~/.claude` and copies MCP servers and
    /// project trust from the main `.claude.json`. Safe to run on every launch.
    public func sync(_ seat: Seat) throws -> SyncReport {
        var report = SyncReport()
        guard !seat.isMain else { return report }

        createSharedTranscriptFolder()
        for name in sharedItemNames() {
            let target = mainSeat.configDir.appendingPathComponent(name)
            let link = seat.configDir.appendingPathComponent(name)

            if let destination = try? fileManager.destinationOfSymbolicLink(atPath: link.path) {
                if destination == target.path || SafeFile.target(of: link).path == SafeFile.target(of: target).path { continue }
                report.conflicts.append(name)
                continue
            }
            if fileManager.fileExists(atPath: link.path) {
                // Claude Code may create an empty folder before the link
                // exists; that one is safe to replace.
                guard isEmptyDirectory(link), rmdir(link.path) == 0 else {
                    report.conflicts.append(name)
                    continue
                }
            }
            do {
                try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
            } catch CocoaError.fileWriteFileExists {
                // Two sessions of one account can start at the same moment.
                continue
            }
            report.linked.append(name)
        }

        report.updatedConfig = try syncClaudeJSON(into: seat)
        return report
    }

    /// Without `~/.claude/projects` there is nothing to link, and Claude Code
    /// would keep the seat's transcripts in a folder of its own.
    private func createSharedTranscriptFolder() {
        let projects = mainSeat.configDir.appendingPathComponent("projects")
        guard !SafeFile.exists(projects) else { return }
        try? fileManager.createDirectory(at: projects, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func sharedItemNames() -> [String] {
        let mainDir = mainSeat.configDir
        let topLevel = (try? fileManager.contentsOfDirectory(atPath: mainDir.path)) ?? []
        let markdown = topLevel.filter { $0.hasSuffix(".md") }
        return (Self.sharedDirectories + Self.sharedFiles + markdown).filter {
            fileManager.fileExists(atPath: mainDir.appendingPathComponent($0).path)
        }
    }

    func isEmptyDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return (try? fileManager.contentsOfDirectory(atPath: url.path))?.isEmpty == true
    }

    /// Fills the shared keys into the seat's `.claude.json`, under Claude
    /// Code's own advisory lock. Never touches `oauthAccount`.
    private func syncClaudeJSON(into seat: Seat) throws -> Bool {
        guard let main = readJSON(mainSeat.claudeJSONURL) else { return false }

        let lock = DirectoryLock(url: URL(fileURLWithPath: seat.claudeJSONURL.path + ".lock"))
        try lock.acquire()
        defer { lock.release() }

        // An existing file that doesn't parse (half-written, empty) would be
        // replaced by the shared keys alone, dropping the seat's login profile.
        let exists = fileManager.fileExists(atPath: seat.claudeJSONURL.path)
        guard let original = readJSON(seat.claudeJSONURL) ?? (exists ? nil : [:]) else { return false }

        let recordURL = seat.configDir.appendingPathComponent(".cswap-sync.json")
        let record = (try? SafeFile.decode([String: String].self, from: recordURL)) ?? [:]
        var fill = SharedConfigFill(copied: record)
        let merged = fill.apply(main: main, to: original)

        if fill.copied != record {
            try SafeFile.write(JSONEncoder().encode(fill.copied), to: recordURL, permissions: 0o600)
        }
        guard !NSDictionary(dictionary: merged).isEqual(to: original) else { return false }
        let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: seat.claudeJSONURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: seat.claudeJSONURL.path)
        return true
    }
}

/// Fills in what a seat's `.claude.json` lacks from the main one and never
/// resets what the seat has.
///
/// To tell the two apart, `copied` remembers a hash of every value that came
/// from main. While the seat still holds that value it follows changes in
/// main, such as a new address of an MCP server; once the seat has another
/// one, it is the seat's own. In a project Claude Code writes `false` and `[]`
/// for what nobody decided yet, so those count as missing there unless the
/// seat had more before.
struct SharedConfigFill {
    /// Path of the value to its hash. Hashes, because MCP servers can carry
    /// tokens.
    private(set) var copied: [String: String]

    init(copied: [String: String]) { self.copied = copied }

    mutating func apply(main: [String: Any], to seat: [String: Any]) -> [String: Any] {
        var merged = seat
        for key in SeatStore.sharedTopLevelKeys {
            fill(key, from: main, into: &merged, path: key, emptyIsMissing: false)
        }
        guard let mainProjects = main["projects"] as? [String: Any] else { return merged }
        var projects = merged["projects"] as? [String: Any] ?? [:]
        for (folder, value) in mainProjects {
            guard let mainProject = value as? [String: Any] else { continue }
            var project = projects[folder] as? [String: Any] ?? [:]
            // One decision in two lists: a server the seat turned off must
            // not come back through the list of enabled ones.
            let decided = Self.serverChoices.contains { key in
                guard let own = project[key], !Self.isEmpty(own) else { return false }
                return !isFromMain(own, path: "projects/\(folder)/\(key)") && mainProject[key].map(Self.hash) != Self.hash(own)
            }
            for key in SeatStore.sharedProjectKeys where !(decided && Self.serverChoices.contains(key)) {
                fill(key, from: mainProject, into: &project, path: "projects/\(folder)/\(key)", emptyIsMissing: true)
            }
            if !project.isEmpty { projects[folder] = project }
        }
        if !projects.isEmpty { merged["projects"] = projects }
        return merged
    }

    private static let serverChoices = ["enabledMcpjsonServers", "disabledMcpjsonServers"]

    private mutating func fill(
        _ key: String, from main: [String: Any], into seat: inout [String: Any], path: String, emptyIsMissing: Bool
    ) {
        guard let mainValue = main[key] else { return }
        // Each MCP server is a decision of its own.
        if key == "mcpServers", let servers = mainValue as? [String: Any] {
            guard !servers.isEmpty, var own = (seat[key] ?? [String: Any]()) as? [String: Any] else { return }
            for name in servers.keys { fill(name, from: servers, into: &own, path: "\(path)/\(name)", emptyIsMissing: false) }
            seat[key] = own
            return
        }
        if emptyIsMissing, Self.isEmpty(mainValue) { return }
        let hash = Self.hash(mainValue)
        if let own = seat[key], !(own is NSNull), Self.hash(own) != hash {
            let follows = emptyIsMissing && Self.isEmpty(own) ? copied[path] == nil : isFromMain(own, path: path)
            guard follows else { return }
        }
        seat[key] = mainValue
        copied[path] = hash
    }

    private func isFromMain(_ value: Any, path: String) -> Bool {
        guard let known = copied[path] else { return false }
        return Self.hash(value) == known
    }

    private static func isEmpty(_ value: Any) -> Bool {
        switch value {
        case is NSNull: return true
        case let list as [Any]: return list.isEmpty
        case let object as [String: Any]: return object.isEmpty
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): return !number.boolValue
        default: return false
        }
    }

    private static func hash(_ value: Any) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
