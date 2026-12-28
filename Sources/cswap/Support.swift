import CSwapKit
import Foundation

extension CSwapCLI {
    /// This binary, with symlinks resolved, also when started through PATH.
    static var ownPath: String {
        let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// The app bundle this binary ships in, if any.
    static var appBundlePath: String? {
        let url = URL(fileURLWithPath: ownPath)
        let contents = url.deletingLastPathComponent().deletingLastPathComponent()
        guard url.deletingLastPathComponent().lastPathComponent == "MacOS", contents.lastPathComponent == "Contents" else { return nil }
        return contents.deletingLastPathComponent().path
    }

    static var version: String {
        guard let app = appBundlePath,
              let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
              let version = info["CFBundleShortVersionString"] as? String else { return "dev" }
        return version
    }

    static var linkedCommandPath: String { store.home.appendingPathComponent(".local/bin/cswap").path }

    /// `~/.local/bin/cswap` when it exists, else this binary.
    static func stableCLIPath() -> String {
        FileManager.default.isExecutableFile(atPath: linkedCommandPath) ? linkedCommandPath : ownPath
    }

    static var accountNames: String { store.seats().map(\.slug).joined(separator: ", ") }

    static func requireSeat(_ slug: String?) throws -> Seat {
        guard let slug else { fail("Name an account. Accounts: \(accountNames)") }
        guard let seat = store.seat(named: slug) else { throw SeatStore.SeatError.notFound(slug) }
        return seat
    }

    static func option(_ name: String, in args: [String]) -> String? {
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    static func ask(_ question: String, default yes: Bool) -> Bool {
        print("\(question) \(Style.dim(yes ? "[Y/n]" : "[y/N]")) ", terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        if answer.isEmpty { return yes }
        return answer.hasPrefix("y") || answer.hasPrefix("j")
    }

    static func prompt(_ label: String) -> String? {
        print("\(label): ", terminator: "")
        fflush(stdout)
        return readLine()?.trimmingCharacters(in: .whitespaces)
    }

    static func abbreviate(_ path: String) -> String {
        // Folder bindings are stored with symlinks resolved, and the home
        // folder can be behind one.
        for home in [store.home.path, store.home.resolvingSymlinksInPath().path] {
            if path == home { return "~" }
            if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        }
        return path
    }

    /// A folder as typed: `~`, relative or absolute.
    static func folderURL(_ path: String) -> URL {
        if path == "~" { return store.home }
        if path.hasPrefix("~/") { return store.home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("cswap: \(message)\n".utf8))
        exit(1)
    }
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Style {
    static let enabled = isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["TERM"] != "dumb"
        && ProcessInfo.processInfo.environment["NO_COLOR"].map(\.isEmpty) != false

    static func wrap(_ code: String, _ text: String) -> String {
        enabled ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    static func bold(_ text: String) -> String { wrap("1", text) }
    static func dim(_ text: String) -> String { wrap("2", text) }
    static func green(_ text: String) -> String { wrap("32", text) }
    static func yellow(_ text: String) -> String { wrap("33", text) }
    static func red(_ text: String) -> String { wrap("31", text) }
    static func cyan(_ text: String) -> String { wrap("36", text) }
}
