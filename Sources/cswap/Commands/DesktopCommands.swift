import CSwapKit
import Foundation

extension CSwapCLI {
    static func desktop(_ args: [String]) throws {
        let desktop = DesktopProfileStore(seats: store)
        guard let name = args.first(where: { !$0.hasPrefix("-") }) else {
            desktopList(desktop)
            return
        }
        let seat = try requireSeat(name)
        let profile = desktop.profile(for: seat)

        if args.contains("--quit") {
            guard let profile, profile.isRunning else {
                print(Style.dim("Claude Desktop isn't running for \(seat.slug)."))
                return
            }
            desktop.quit(profile)
            print(Style.green("✓ ") + "Quit Claude Desktop for \(Style.bold(seat.slug)).")
            return
        }

        switch try desktop.open(seat: seat) {
        case .activated:
            print(Style.green("✓ ") + "Claude Desktop for \(Style.bold(seat.slug)) is already open; brought it to the front.")
        case .launched where profile?.isLoggedIn == true:
            print(Style.green("✓ ") + "Opened Claude Desktop for \(Style.bold(seat.slug)).")
        case .launched:
            let email = store.profile(of: seat)?.email
            print(Style.green("✓ ") + "Opened a new Claude Desktop profile for \(Style.bold(seat.slug)).")
            print(Style.dim("  Log in there\(email.map { " as \($0)" } ?? ""). The browser signs in whichever claude.ai account it has open."))
        }
    }

    static func desktopList(_ desktop: DesktopProfileStore) {
        guard desktop.appURL != nil else {
            print(Style.dim("Claude Desktop isn't installed."))
            return
        }
        let seats = store.seats()
        let assigned = desktop.assign(desktop.profiles(), to: seats)
        let nameWidth = max(seats.map(\.slug.count).max() ?? 4, 4)
        for seat in seats {
            let name = Style.bold(seat.slug.padding(toLength: nameWidth, withPad: " ", startingAt: 0))
            let profiles = assigned[seat.slug] ?? []
            guard let profile = DesktopProfileStore.preferred(profiles) else {
                print("  \(name)  " + Style.dim("no profile; open one with cswap desktop \(seat.slug)"))
                continue
            }
            let label = (profile.isRunning ? "open" : profile.isLoggedIn ? "logged in" : "not logged in")
                .padding(toLength: 13, withPad: " ", startingAt: 0)
            let state = profile.isRunning ? Style.green(label) : profile.isLoggedIn ? label : Style.yellow(label)
            let extra = profiles.count > 1 ? Style.dim("  +\(profiles.count - 1) more") : ""
            print("  \(name)  \(state)  " + Style.dim(abbreviate(profile.dataDir.path)) + extra)
        }
    }
}
