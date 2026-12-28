import CSwapKit

extension AppModel {
    /// Running sessions keep their account and no login changes.
    func makeDefault(_ account: Account) async {
        do {
            try await accounts.setDefault(account)
            notices.confirm("New sessions use \(names.name(account)).")
        } catch {
            fail(error)
        }
    }

    func makeBestDefault() async {
        guard let best = AccountPicker.best(among: accounts.accounts, usage: accounts.usage, policy: limits.policy) else {
            notices.fail("No account has room right now.")
            return
        }
        guard best.id != accounts.activeID else {
            notices.confirm("\(names.name(best)) already has the most room.")
            return
        }
        await makeDefault(best)
    }

    /// While the default is full, new sessions would start blocked. They go
    /// to the account with the most room and come back once it has some.
    func leaveFullDefault() async {
        guard let current = accounts.active else { return }
        let switches = limits.settings.switchesAtLimit
        let policy = limits.policy
        do {
            if accounts.isAvoidingDefault, let preferred = accounts.preferred {
                let hasRoom = preferred.account.isLoggedIn
                    && AccountPicker.headroom(preferred.usage, policy: policy) != nil
                    && !AccountPicker.isExhausted(preferred.usage, policy: policy)
                if !switches || hasRoom {
                    try await accounts.setTemporaryDefault(preferred.account)
                    if switches { notices.confirm("\(names.name(preferred.account)) has room again. New sessions use it.") }
                    return
                }
            }
            guard switches, AccountPicker.isExhausted(current.usage, policy: policy),
                  let best = AccountPicker.best(
                      among: accounts.accounts, usage: accounts.usage, otherThan: current.account, policy: policy
                  )
            else { return }
            try await accounts.setTemporaryDefault(best)
            notices.confirm("\(names.name(current.account)) is at its limit. New sessions use \(names.name(best)) for now.")
        } catch {
            fail(error)
        }
    }
}
