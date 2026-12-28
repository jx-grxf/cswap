import CryptoKit
import Foundation

/// One Claude Code account, isolated in its own configuration directory.
///
/// The `main` seat is the plain `~/.claude` setup Claude Code uses without
/// `CLAUDE_CONFIG_DIR`. Every other seat lives in `~/.cswap/<slug>` and
/// is launched with `CLAUDE_CONFIG_DIR` pointing there, which gives it its own
/// login, its own `.claude.json` and its own Keychain item.
public struct Seat: Identifiable, Hashable, Sendable {
    public static let mainSlug = "main"

    public let slug: String
    public let configDir: URL

    public var id: String { slug }
    public var isMain: Bool { slug == Self.mainSlug }

    public init(slug: String, configDir: URL) {
        self.slug = slug
        // Foundation adds a trailing slash only when the folder exists, which
        // would make a new seat differ from the same one listed later.
        self.configDir = URL(fileURLWithPath: configDir.standardizedFileURL.path, isDirectory: true)
    }

    /// `CLAUDE_CONFIG_DIR` value for this seat, or nil for `main`.
    public var configDirEnvironmentValue: String? {
        isMain ? nil : configDir.path
    }

    /// Without `CLAUDE_CONFIG_DIR`, `.claude.json` sits in $HOME rather than
    /// inside `~/.claude`.
    public var claudeJSONURL: URL {
        if isMain {
            return configDir.deletingLastPathComponent().appendingPathComponent(".claude.json")
        }
        return configDir.appendingPathComponent(".claude.json")
    }

    public var credentialsFileURL: URL {
        configDir.appendingPathComponent(".credentials.json")
    }

    /// Claude Code keys its macOS Keychain item to the config directory:
    /// `Claude Code-credentials` by default, plus `-<first 8 hex chars of
    /// sha256(dir)>` when `CLAUDE_CONFIG_DIR` is set.
    public var keychainService: String {
        guard let dir = configDirEnvironmentValue else { return "Claude Code-credentials" }
        let digest = SHA256.hash(data: Data(dir.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-\(hex.prefix(8))"
    }

    /// Rule for a new account's name.
    public static func isValidSlug(_ slug: String) -> Bool {
        // A name like `desktop` would be shadowed by the subcommand.
        isSeatFolderName(slug) && !CLICommands.names.contains(slug)
    }

    /// Slugs become directory names and CLI arguments, so keep them boring.
    /// An existing seat may carry a name that only later became a command.
    static func isSeatFolderName(_ slug: String) -> Bool {
        guard (1...32).contains(slug.count), slug != mainSlug else { return false }
        guard let first = slug.unicodeScalars.first, CharacterSet.lowercaseLetters.contains(first) else {
            return false
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return slug.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

/// The claude.ai identity a seat is logged in with, read from the seat's
/// `.claude.json`.
public struct SeatProfile: Equatable, Sendable {
    public var email: String
    public var organizationName: String?
    /// claude.ai account id; Claude Desktop records the same id, which is
    /// how a Desktop profile is matched to its seat.
    public var accountUUID: String?
}

/// One live Claude Code process, as recorded in `<config>/sessions/<pid>.json`.
public struct RunningSession: Identifiable, Hashable, Sendable, Decodable {
    public var pid: Int32
    public var sessionId: String
    public var cwd: String?
    public var name: String?
    /// `busy` while a reply is running, `idle` while it waits for input.
    public var status: String?
    /// Milliseconds since epoch.
    public var startedAt: Double?
    /// When the last prompt was typed, in milliseconds since epoch.
    public var promptedAt: Double?
    /// Claude Code's `entrypoint`: cli, claude-desktop, …
    public var entrypoint: String?
    /// Filled in by `SeatStore`; not part of the record.
    public var seatSlug: String = ""

    public var id: Int32 { pid }
    public var isBusy: Bool { status == "busy" }

    /// Folder name, or the session's own name when it has none.
    public var title: String {
        if let name, !name.isEmpty { return name }
        if let cwd { return (cwd as NSString).lastPathComponent }
        return "Session \(pid)"
    }

    private enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, name, status, startedAt, promptedAt, entrypoint
    }
}

enum SessionID {
    /// Session ids become file names; one from outside must not leave the folder.
    static func isValid(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): return true
            default: return false
            }
        }
    }
}

/// Read-only view of a seat's OAuth credential. CSwapKit never refreshes or
/// writes these — Claude Code owns the refresh-token lineage of every seat.
public struct SeatCredentials: Sendable {
    public var accessToken: String
    /// Milliseconds since epoch.
    public var expiresAt: Double
    public var subscriptionType: String?

    public var isAccessTokenExpired: Bool {
        Date(timeIntervalSince1970: expiresAt / 1000) <= Date().addingTimeInterval(60)
    }

    public var planLabel: String? {
        switch subscriptionType {
        case "max": return "Max"
        case "pro": return "Pro"
        case "enterprise": return "Enterprise"
        case "team": return "Team"
        default: return subscriptionType?.capitalized
        }
    }
}
