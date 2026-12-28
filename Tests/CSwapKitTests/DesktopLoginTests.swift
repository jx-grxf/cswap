import Foundation
import Testing
@testable import CSwapKit

struct DesktopLoginTests {
    private func account(_ slug: String, _ login: String, loggedIn: Bool = true) -> Account {
        Account(
            seat: Seat(slug: slug, configDir: URL(fileURLWithPath: "/tmp/\(slug)")),
            email: "\(login)@example.com", isLoggedIn: loggedIn, accountUUID: login
        )
    }

    private func isForeign(desktop login: String?, for account: Account, among others: [Account] = []) -> Bool {
        let profile = login.map {
            DesktopProfile(dataDir: URL(fileURLWithPath: "/tmp/desktop"), folderSlug: account.id, accountUUID: $0, isLoggedIn: true)
        }
        return AccountLoader.hasForeignLogin(profile, for: account, among: [account] + others)
    }

    @Test func anotherLoginInDesktopIsForeign() {
        #expect(isForeign(desktop: "stranger", for: account("main", "a"), among: [account("work", "b")]))
        #expect(!isForeign(desktop: "a", for: account("main", "a")))
        #expect(!isForeign(desktop: nil, for: account("main", "a")))
    }

    @Test func desktopIsNotBlamedWhenTheAccountHasTheWrongLogin() {
        #expect(!isForeign(desktop: "a", for: account("main", "b"), among: [account("work", "b")]))
        #expect(!isForeign(desktop: "a", for: account("main", "b", loggedIn: false)))
    }
}
