import CSwapKit
import Foundation
import Observation

/// The three steps of adding an account. The second one also logs an
/// existing account in again.
@MainActor
@Observable
final class AddAccountModel {
    enum Step: Int, CaseIterable, Comparable {
        case name, login, done

        static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private(set) var step: Step
    /// An account that existed before this window opened.
    let isExisting: Bool
    private(set) var accountID: String?

    var name = "" {
        didSet {
            let clean = name.lowercased().replacingOccurrences(of: " ", with: "-")
            if clean != name { name = clean }
        }
    }
    var email = ""
    private(set) var nameProblem: String?
    private(set) var isCreating = false

    private(set) var loginStarted: Date?
    private(set) var loginProblem: String?

    @ObservationIgnored let app: AppModel
    /// Changes with every new login; tells a repeated login from the old one.
    @ObservationIgnored private var oldExpiry: Double?

    /// Without a login after this long, the window says where to look.
    static let patience: TimeInterval = 120

    init(app: AppModel, loggingIn account: String?) {
        self.app = app
        accountID = account
        isExisting = account != nil
        step = account == nil ? .name : .login
    }

    var item: AccountItem? { accountID.flatMap(app.accounts.item) }
    var shownName: String {
        item.map { app.names.name($0.account) } ?? name
    }

    // MARK: - Name

    /// "work" next to a private address, "personal" next to a company's.
    func suggestName() async {
        guard step == .name, name.isEmpty else { return }
        let domain = app.accounts.item(Seat.mainSlug)?.account.email?.split(separator: "@").last.map { $0.lowercased() }
        let isPrivate = domain.map { d in
            ["gmail.", "googlemail.", "icloud.", "me.com", "outlook.", "hotmail.", "gmx.", "proton", "yahoo.", "web.de"]
                .contains(where: d.hasPrefix)
        } ?? true
        let words = isPrivate ? ["work", "client", "team"] : ["personal", "client", "team"]
        let store = app.seats
        let free = await offMain { () -> String in
            (words + (2...200).map { "account-\($0)" }).first { store.nameProblem($0) == nil } ?? ""
        }
        if name.isEmpty { name = free }
    }

    func checkName() async {
        let (store, candidate) = (app.seats, name)
        let problem = await offMain { store.nameProblem(candidate) }
        guard candidate == name else { return }
        nameProblem = problem
    }

    /// An account here that already uses the typed address.
    var accountWithEmail: Account? {
        let typed = email.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        return app.accounts.accounts.first { $0.email?.caseInsensitiveCompare(typed) == .orderedSame }
    }

    func create() async {
        guard !isCreating, nameProblem == nil, !name.isEmpty else { return }
        isCreating = true
        defer { isCreating = false }
        do {
            accountID = try await app.accounts.create(name).id
            step = .login
        } catch {
            nameProblem = error.userMessage
        }
    }

    // MARK: - Login

    func openLogin() async {
        guard let item else { return }
        loginProblem = nil
        let seat = item.account.seat
        if item.account.isLoggedIn {
            oldExpiry = await offMain { SeatCredentialReader().credentials(for: seat)?.expiresAt }
        }
        do {
            try await app.startLogin(seat, email: email.trimmingCharacters(in: .whitespaces))
            loginStarted = Date()
        } catch {
            loginProblem = app.names.redact(error.userMessage, accounts: app.accounts.accounts)
        }
    }

    /// Opens the login when the step begins, then looks for it every two
    /// seconds until the window moves on.
    func watchForLogin() async {
        guard step == .login else { return }
        await openLogin()
        while !Task.isCancelled, step == .login {
            if await hasLanded() {
                step = .done
                let app = app
                // Outlives this window, or closing it would cancel the fetch.
                Task { await app.refreshUsage(force: true) }
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func hasLanded() async -> Bool {
        guard loginStarted != nil, let item else { return false }
        await app.accounts.load(AccountLoadRequest(seats: [item.id]))
        guard item.account.isLoggedIn else { return false }
        guard let oldExpiry else { return true }
        let seat = item.account.seat
        return await offMain { SeatCredentialReader().credentials(for: seat)?.expiresAt } != oldExpiry
    }

    /// Another account that was already logged in with the same address.
    var duplicate: Account? {
        accountID.flatMap { app.accounts.duplicates[$0] }.flatMap { app.accounts.item($0)?.account }
    }

    /// The browser was signed in to another address than the typed one.
    var unexpectedEmail: String? {
        let typed = email.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, let actual = item?.account.email,
              actual.caseInsensitiveCompare(typed) != .orderedSame else { return nil }
        return app.names.email(actual)
    }

    func logInAgain() {
        loginStarted = nil
        oldExpiry = nil
        step = .login
    }

    /// Nothing is in the account yet, so no question is needed.
    func discard() async {
        guard let account = item?.account else { return }
        await app.remove(account)
    }
}
