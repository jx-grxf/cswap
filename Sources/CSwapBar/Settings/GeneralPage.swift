import CSwapKit
import ServiceManagement
import SwiftUI

struct GeneralPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            NoticeSection()
            LimitSection()
            StoppedSessionsSection()

            Section("Limits") {
                Picker(selection: $preferences.refreshMinutes) {
                    ForEach(Preferences.refreshChoices, id: \.self) { Text("\($0) minutes").tag($0) }
                } label: {
                    Text("Check every")
                    Text("Anthropic allows about 30 checks per account and hour. An account nobody uses is not checked.")
                }
                .accessibilityLabel("Check limits every")
                .onChange(of: preferences.refreshMinutes) { app.restartRefreshing() }
            }

            Section("Claude Desktop") {
                SettingToggle(
                    "Claude Desktop per account",
                    detail: app.accounts.isDesktopInstalled
                        ? "Each account opens in a Claude Desktop window with its own login. MCP servers of your normal setup carry over, extensions don't."
                        : "Claude Desktop isn't installed on this Mac.",
                    isOn: $preferences.showsDesktop
                )
                .disabled(!app.accounts.isDesktopInstalled)
            }

            Section("Privacy") {
                SettingToggle(
                    "Hide names and addresses",
                    detail: "For screenshots and screen sharing. Accounts, sessions and folders appear without their names everywhere in CSwap.",
                    isOn: Binding(get: { preferences.hidesPrivateData }, set: { _ in app.togglePrivateData() })
                )
            }

            Section("System") {
                LaunchAtLoginToggle()
                LabeledContent {
                    if app.accounts.isSetUp {
                        Button("Set Up Again") { Task { await app.setUp() } }.disabled(app.isSettingUp)
                    } else {
                        Button("Set Up") { Task { await app.setUp() } }.disabled(app.isSettingUp)
                    }
                } label: {
                    Text("Terminal commands")
                    Text(app.accounts.isSetUp
                        ? "cswap, /swap and the default account for claude are installed."
                        : "Not installed. Adds cswap, /swap and one line to your shell's startup file.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct LimitSection: View {
    @Environment(AppModel.self) private var app
    @State private var threshold = 99.0

    private static let range = 50.0...99.0

    /// Models that have a limit of their own in any account.
    private var models: [String] {
        var names = Set(app.accounts.items.flatMap { $0.usage?.scoped.map(\.name) ?? [] })
        if let chosen = app.limits.policy.model { names.insert(chosen) }
        return names.sorted()
    }

    var body: some View {
        let settings = app.limits.settings
        Section {
            SettingToggle(
                "Switch at the limit",
                detail: "While the default account is full, new sessions use the one with the most room, then go back. Running sessions stay where they are.",
                isOn: Binding(
                    get: { settings.switchesAtLimit },
                    set: { value in Task { await app.updateLimits { $0.switchesAtLimit = value } } }
                )
            )
            LabeledContent {
                HStack {
                    // Rounded here: with a step the slider draws fifty ticks.
                    Slider(
                        value: Binding(get: { threshold }, set: { threshold = $0.rounded() }), in: Self.range
                    )
                    .labelsHidden()
                    .accessibilityLabel("Full at")
                    .accessibilityValue("\(Int(threshold)) percent")
                    .frame(width: 150)
                    Text("\(Int(threshold))%")
                        .monospacedDigit()
                        .frame(minWidth: 38, alignment: .trailing)
                }
            } label: {
                Text("Full at")
                Text("Lower it to leave room for sessions that are already running.")
            }
            Picker(selection: Binding(
                get: { settings.limits.model },
                set: { value in Task { await app.updateLimits { $0.limits.model = value } } }
            )) {
                Text("None").tag(String?.none)
                ForEach(models, id: \.self) { Text($0).tag(String?.some($0)) }
            } label: {
                Text("Model that matters")
                Text(models.isEmpty
                    ? "Models with a weekly limit of their own appear here once an account reports one."
                    : "Its own weekly limit then counts too, next to the 5-hour and the weekly one.")
            }
            .accessibilityLabel("Model that matters")
            .disabled(models.isEmpty)
        } header: {
            Text("New sessions")
        }
        .onChange(of: settings.limits.threshold, initial: true) { _, value in threshold = value }
        .task(id: threshold) {
            // Written once the slider rests, not for every step of a drag.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { await save() }
        }
    }

    private func save() async {
        let value = threshold
        guard value != app.limits.policy.threshold else { return }
        await app.updateLimits { $0.limits.threshold = value }
    }
}

private struct StoppedSessionsSection: View {
    @Environment(AppModel.self) private var app
    @State private var access = LimitNotifier.Access.unavailable

    var body: some View {
        Section {
            SettingToggle(
                "Offer to continue stopped sessions",
                detail: "When a session stops at its limit, the menu offers to continue it with another account. Adds one hook to Claude Code's settings.json that tells CSwap about it. Turning this off removes that hook.",
                isOn: Binding(
                    get: { app.limits.isHookInstalled },
                    set: { value in Task { await setHook(value) } }
                )
            )
            .disabled(app.limits.isChangingHook)

            if app.limits.isHookInstalled, access != .unavailable {
                SettingToggle(
                    "Notify me too",
                    detail: access == .denied
                        ? "Notifications for CSwap are off in System Settings > Notifications."
                        : "A notification with a button to continue. Nothing moves without a click.",
                    isOn: Binding(
                        get: { app.preferences.notifiesAtLimit && access == .granted },
                        set: { value in Task { await setNotifications(value) } }
                    )
                )
                .disabled(access == .denied)
            }
        } header: {
            Text("Sessions stopped by a limit")
        }
        .task { access = await app.notifier.access() }
    }

    private func setHook(_ enabled: Bool) async {
        guard let cli = await app.cliPath() else { return app.notices.fail(AppModel.missingCLI) }
        do {
            try await app.limits.setHook(enabled, cliPath: cli)
            await app.limits.loadPending()
        } catch {
            app.fail(error)
        }
    }

    private func setNotifications(_ enabled: Bool) async {
        if enabled { access = await app.notifier.requestAccess() }
        app.preferences.notifiesAtLimit = enabled && access == .granted
    }
}

private struct LaunchAtLoginToggle: View {
    @State private var status = SMAppService.Status.notRegistered
    @State private var problem: String?

    var body: some View {
        SettingToggle(
            "Open at login",
            detail: problem ?? (status == .requiresApproval
                ? "Waiting for your approval in System Settings > General > Login Items."
                : "Keeps the limits in the menu bar after a restart."),
            isOn: Binding(
                // Waiting for approval means registered; shown as off it
                // would invite a second registration.
                get: { status == .enabled || status == .requiresApproval },
                set: { value in Task { await set(value) } }
            )
        )
        .task { status = await offMain { SMAppService.mainApp.status } }
    }

    private func set(_ enabled: Bool) async {
        do {
            try await offMain {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            }
            problem = nil
        } catch {
            problem = error.userMessage
        }
        status = await offMain { SMAppService.mainApp.status }
    }
}
