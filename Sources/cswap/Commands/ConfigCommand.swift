import CSwapKit
import Foundation

extension CSwapCLI {
    static let thresholds = 50.0...100.0

    static func config(_ args: [String]) async throws {
        let settings = SettingsStore(seats: store)
        let hook = LimitHook(seats: store)
        guard let key = args.first else {
            let current = settings.load()
            let rows = [
                ("switch-at-limit", current.switchesAtLimit ? "on" : "off", "Move new sessions to another account while the default is full"),
                ("threshold", percent(current.limits.threshold), "Percent used at which an account counts as full"),
                ("model", current.limits.model ?? "none", "Model whose own weekly limit counts too"),
                ("limit-hook", hook.isInstalled ? "on" : "off", "Notice sessions that stop at a limit"),
            ]
            for (name, value, note) in rows {
                print("\(Style.bold(TextWidth.pad(name, to: 16)))\(TextWidth.pad(value, to: 8))\(Style.dim(note))")
            }
            print(Style.dim("\nChange one with: cswap config <key> <value>. The menu bar app uses the same settings."))
            return
        }

        var value = args.dropFirst().joined(separator: " ")
        switch key {
        case "switch-at-limit":
            guard !value.isEmpty else { return print(settings.load().switchesAtLimit ? "on" : "off") }
            let isOn = try toggle(value)
            try settings.update { $0.switchesAtLimit = isOn }
        case "threshold":
            guard !value.isEmpty else { return print(percent(settings.load().limits.threshold)) }
            guard let number = Double(value.replacingOccurrences(of: "%", with: "")), thresholds.contains(number) else {
                throw Failure("The threshold is a percentage from 50 to 100.")
            }
            try settings.update { $0.limits.threshold = number }
            value = percent(number)
        case "model":
            guard !value.isEmpty else { return print(settings.load().limits.model ?? "none") }
            let model = ["none", "off"].contains(value.lowercased()) ? nil : knownModels(UsageCache.load()).first {
                $0.caseInsensitiveCompare(value) == .orderedSame
            } ?? value
            try settings.update { $0.limits.model = model }
            value = model ?? "none"
            if let model, !knownModels(UsageCache.load()).contains(model) {
                print(Style.yellow("! ") + "No account reports a limit for \(model) yet, so it changes nothing for now.")
            }
        case "limit-hook":
            guard !value.isEmpty else { return print(hook.isInstalled ? "on" : "off") }
            try setLimitHook(try toggle(value))
        default:
            throw Failure("No setting named \u{201C}\(key)\u{201D}. Settings: switch-at-limit, threshold, model, limit-hook")
        }
        print(Style.green("✓ ") + "\(key) is now \(value).")
    }

    static func setLimitHook(_ isOn: Bool) throws {
        let hook = LimitHook(seats: store)
        if isOn { try hook.install(cliPath: stableCLIPath()) } else { try hook.uninstall() }
        guard hook.isInstalled == isOn else {
            throw Failure("Couldn't turn the limit hook \(isOn ? "on" : "off").")
        }
    }

    /// Models any account has a limit of its own for.
    static func knownModels(_ usage: [String: UsageSnapshot]) -> [String] {
        Array(Set(usage.values.flatMap { $0.scoped.map(\.name) })).sorted()
    }

    static func percent(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))%" : "\(value)%"
    }

    private static func toggle(_ value: String) throws -> Bool {
        switch value.lowercased() {
        case "on", "true", "yes", "1": return true
        case "off", "false", "no", "0": return false
        default: throw Failure("Use on or off.")
        }
    }
}
