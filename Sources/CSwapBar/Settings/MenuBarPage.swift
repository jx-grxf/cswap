import SwiftUI

struct MenuBarPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                preview
            }
            .listRowInsets(EdgeInsets())
            Section {
                SettingToggle(
                    "Show the 5-hour limit",
                    detail: "How much of it the account for new sessions has used.",
                    isOn: $preferences.menuBarShowsUsage
                )
                SettingToggle(
                    "Show the account",
                    detail: "The name of the account new sessions use.",
                    isOn: $preferences.menuBarShowsAccount
                )
            } footer: {
                Footnote("An hourglass joins the icon while a session waits at its limit.")
            }
        }
        .formStyle(.grouped)
    }

    /// The real label with today's numbers on a piece of menu bar.
    private var preview: some View {
        HStack(spacing: Theme.Space.l) {
            Spacer()
            MenuBarLabel(app: app)
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, 3)
                .background(Theme.trackFill, in: .capsule)
            Group {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Text(app.clock.now, format: .dateTime.hour().minute())
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .font(.system(size: 13))
        .padding(.horizontal, Theme.Space.l)
        .frame(height: 56)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Preview")
    }
}
