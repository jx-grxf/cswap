import AppKit
import CSwapKit
import SwiftUI

struct MenuBarLabel: View {
    let app: AppModel

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: MenuBarIcon.statusIcon)
            if !app.limits.pending.isEmpty {
                Image(systemName: "hourglass")
                    .accessibilityLabel("A session is waiting at its limit")
            }
            if let text = Self.text(app) {
                Text(text)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("CSwap")
        .accessibilityValue(Self.text(app) ?? "")
    }

    static func text(_ app: AppModel) -> String? {
        // The 5-hour window resets while no number changes.
        _ = app.clock.now
        guard let active = app.accounts.active else { return nil }
        var parts: [String] = []
        if app.preferences.menuBarShowsAccount { parts.append(app.names.name(active.account)) }
        if app.preferences.menuBarShowsUsage, let five = active.usage?.fiveHour {
            parts.append("\(Int(five.currentUtilization.rounded()))%")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// `MenuBarExtra` has no call to open its window, so press its button.
@MainActor
enum StatusItem {
    static func openMenu() {
        for window in NSApp.windows where window.className == "NSStatusBarWindow" {
            guard window.responds(to: NSSelectorFromString("statusItem")),
                  let item = window.value(forKey: "statusItem") as? NSStatusItem else { continue }
            item.button?.performClick(nil)
            return
        }
    }
}
