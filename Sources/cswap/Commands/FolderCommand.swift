import CSwapKit
import Foundation

extension CSwapCLI {
    static func folder(_ args: [String]) throws {
        let bindings = FolderBindingStore(seats: store)
        let current = FileManager.default.currentDirectoryPath
        switch args.first ?? "list" {
        case "list", "ls":
            listFolders(bindings.all())
        case "set":
            guard args.count > 1 else { fail("Usage: cswap folder set <account> [path]") }
            let seat = try requireSeat(args[1])
            let url = folderURL(args.count > 2 ? args[2] : current)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                fail("\(abbreviate(url.path)) isn't a folder.")
            }
            try bindings.bind(url, to: seat.slug)
            print(Style.green("✓ ") + "`claude` in \(Style.bold(abbreviate(url.path))) and below starts \(Style.bold(seat.slug)).")
            if !ShellIntegration(store: store).isInstalled {
                print(Style.yellow("! ") + "Plain `claude` doesn't go through cswap yet. Run: cswap setup")
            }
        case "unset", "remove", "rm":
            let url = folderURL(args.count > 1 ? args[1] : current)
            let before = bindings.all()
            try bindings.unbind(url)
            guard bindings.all().count < before.count else {
                let parent = bindings.binding(for: url).map { " It follows \(abbreviate($0.path)) (\($0.slug))." } ?? ""
                fail("\(abbreviate(url.path)) has no account of its own.\(parent)")
            }
            let next = bindings.binding(for: url)?.slug ?? store.defaultSeat().slug
            print(Style.green("✓ ") + "`claude` in \(Style.bold(abbreviate(url.path))) starts \(Style.bold(next)) again.")
        default:
            fail("Usage: cswap folder [list | set <account> [path] | unset [path]]")
        }
    }

    private static func listFolders(_ bindings: [FolderBinding]) {
        guard !bindings.isEmpty else {
            print(Style.dim("No folder has an account of its own. Bind this one with: cswap folder set <account>"))
            return
        }
        let known = Set(store.seats().map(\.slug))
        let width = bindings.map { TextWidth.of($0.slug) }.max() ?? 0
        for binding in bindings {
            var notes: [String] = []
            if !known.contains(binding.slug) { notes.append("no such account, the default is used") }
            if !FileManager.default.fileExists(atPath: binding.path) { notes.append("folder is gone") }
            let note = notes.isEmpty ? "" : Style.yellow("  ! " + notes.joined(separator: ", "))
            print("\(Style.bold(TextWidth.pad(binding.slug, to: width)))  \(TextWidth.printable(abbreviate(binding.path)))\(note)")
        }
    }
}
