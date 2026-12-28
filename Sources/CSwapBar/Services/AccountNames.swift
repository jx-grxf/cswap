import CSwapKit
import Foundation

/// How the UI names accounts. With private data hidden, for screenshots and
/// screen recordings, slugs become "Account N" and addresses keep only their
/// first letters and the top-level domain.
struct AccountNames: Equatable {
    var hidesPrivateData = false
    /// Seat slugs in list order; "Account N" follows this order.
    var order: [String] = []

    func name(_ info: Account) -> String {
        guard hidesPrivateData else { return info.title }
        let index = order.firstIndex(of: info.id) ?? order.count
        return "Account \(index + 1)"
    }

    func email(_ info: Account) -> String? {
        guard let email = info.email else { return nil }
        return hidesPrivateData ? Self.mask(email) : email
    }

    /// The address, or the name for an account without a login.
    func label(_ info: Account) -> String {
        email(info) ?? name(info)
    }

    /// A fixed number of dots, so the mask does not give away the length.
    static func mask(_ email: String) -> String {
        let dots = String(repeating: "•", count: 5)
        guard let at = email.lastIndex(of: "@") else { return email.prefix(1) + dots }
        let local = email[..<at]
        let domain = email[email.index(after: at)...]
        guard let dot = domain.lastIndex(of: ".") else {
            return "\(local.prefix(1))\(dots)@\(domain.prefix(1))\(dots)"
        }
        return "\(local.prefix(1))\(dots)@\(domain[..<dot].prefix(1))\(dots)\(domain[dot...])"
    }
}
