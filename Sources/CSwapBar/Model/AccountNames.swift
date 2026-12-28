import CSwapKit
import Foundation

/// How the UI names accounts. With private data hidden, for screenshots and
/// screen recordings, names become "Account N", sessions and folders lose
/// theirs, and addresses keep only their first letters and top-level domain.
struct AccountNames: Equatable {
    var hidesPrivateData = false
    /// Account names in list order; "Account N" follows this order.
    var order: [String] = []

    private static let dots = String(repeating: "•", count: 5)

    func name(_ account: Account) -> String { name(slug: account.id) }

    func name(slug: String) -> String {
        guard hidesPrivateData else { return slug }
        guard let index = order.firstIndex(of: slug) else { return "Removed account" }
        return "Account \(index + 1)"
    }

    func email(_ account: Account) -> String? {
        account.email.map(email)
    }

    func email(_ address: String) -> String {
        hidesPrivateData ? Self.mask(address) : address
    }

    func bucket(_ bucket: StatsBucket) -> String {
        bucket.seatSlug.map(name(slug:)) ?? bucket.title
    }

    func session(_ session: RunningSession) -> String {
        hidesPrivateData ? "Session \(session.pid)" : session.title
    }

    /// Path with `~` for the home folder.
    func path(_ path: String, home: URL) -> String {
        guard !hidesPrivateData else { return "~/" + Self.dots }
        // Folders are stored with symlinks resolved, and home can be behind one.
        for base in [home.path, home.resolvingSymlinksInPath().path] where path == base || path.hasPrefix(base + "/") {
            return "~" + path.dropFirst(base.count)
        }
        return path
    }

    /// Masks accounts in a message CSwapKit worded, such as an error.
    func redact(_ text: String, accounts: [Account]) -> String {
        guard hidesPrivateData else { return text }
        var result = text
        for account in accounts {
            if let email = account.email {
                result = result.replacingOccurrences(of: email, with: Self.mask(email), options: .caseInsensitive)
            }
            // `main` is the same word on every Mac and part of normal sentences.
            guard !account.seat.isMain else { continue }
            let pattern = "(?<![\\w-])\(NSRegularExpression.escapedPattern(for: account.id))(?![\\w-])"
            result = result.replacingOccurrences(of: pattern, with: name(account), options: .regularExpression)
        }
        return result
    }

    /// A fixed number of dots, so the mask does not give away the length.
    static func mask(_ email: String) -> String {
        guard let at = email.lastIndex(of: "@") else { return email.prefix(1) + dots }
        let local = email[..<at]
        let domain = email[email.index(after: at)...]
        guard let dot = domain.lastIndex(of: ".") else {
            return "\(local.prefix(1))\(dots)@\(domain.prefix(1))\(dots)"
        }
        return "\(local.prefix(1))\(dots)@\(domain[..<dot].prefix(1))\(dots)\(domain[dot...])"
    }
}
