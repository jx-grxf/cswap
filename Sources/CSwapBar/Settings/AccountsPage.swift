import CSwapKit
import SwiftUI

struct AccountsPage: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""

    private var items: [AccountItem] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return app.accounts.items }
        let names = app.names
        return app.accounts.items.filter {
            names.name($0.account).localizedCaseInsensitiveContains(text)
                || names.email($0.account)?.localizedCaseInsensitiveContains(text) == true
        }
    }

    var body: some View {
        Form {
            NoticeSection()
            Section {
                ForEach(items) { item in
                    NavigationLink(value: item.id) { AccountLine(item: item) }
                }
                if items.isEmpty {
                    Text("No account matches \u{201C}\(query)\u{201D}.").foregroundStyle(.secondary)
                }
            } footer: {
                Footnote("Every account has its own login. Settings, skills, plugins, memory and transcripts are shared with main.")
            }
        }
        .formStyle(.grouped)
        .modifier(SearchWhenLong(query: $query, isLong: app.accounts.items.count >= Theme.searchThreshold))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Account", systemImage: "plus") { Windows.showAddAccount() }
                    .help("Add Account")
            }
        }
    }
}

private struct SearchWhenLong: ViewModifier {
    @Binding var query: String
    let isLong: Bool

    func body(content: Content) -> some View {
        if isLong {
            content.searchable(text: $query, prompt: "Name or email")
        } else {
            content
        }
    }
}

private struct AccountLine: View {
    let item: AccountItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let account = item.account
        HStack(spacing: 10) {
            AccountAvatar(name: app.names.name(account), isActive: app.accounts.activeID == item.id, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(app.names.name(account)).fontWeight(.medium)
                    if let plan = account.planLabel { PlanBadge(plan: plan) }
                }
                Text(app.names.email(account) ?? "No login yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer()
            state.font(.callout)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var state: some View {
        switch app.status(of: item) {
        case .notLoggedIn:
            StatusLabel(text: "Not logged in", symbol: "person.crop.circle.badge.questionmark")
        case .loginExpired:
            StatusLabel(text: "Login expired", symbol: "key.slash", tone: .warning)
        default:
            if app.accounts.duplicates[item.id] != nil {
                StatusLabel(text: "Same login twice", symbol: "exclamationmark.triangle.fill", tone: .warning)
            } else if app.accounts.preferredID == item.id {
                StatusLabel(text: "Default", symbol: "checkmark.circle.fill")
            }
        }
    }
}

/// Everything about one account.
struct AccountPage: View {
    let id: String
    @Environment(AppModel.self) private var app

    var body: some View {
        if let item = app.accounts.item(id) {
            Form {
                NoticeSection()
                login(item)
                newSessions(item)
                limits(item)
                if app.preferences.showsDesktop, app.accounts.isDesktopInstalled { desktop(item) }
                files(item)
                if !item.account.seat.isMain { removal(item) }
            }
            .formStyle(.grouped)
            .navigationTitle(app.names.name(item.account))
        } else {
            ContentUnavailableView("This account was removed", systemImage: "person.crop.circle.badge.xmark")
        }
    }

    private func login(_ item: AccountItem) -> some View {
        let account = item.account
        let status = app.status(of: item)
        return Section {
            LabeledContent("Email", value: app.names.email(account) ?? "Not logged in")
            if let plan = account.planLabel { LabeledContent("Plan", value: plan) }
            if let organization = account.organizationName, !app.names.hidesPrivateData {
                LabeledContent("Organization", value: organization)
            }
            LabeledContent {
                Button(account.isLoggedIn ? "Log In Again…" : "Log In…") { Windows.showAddAccount(loggingIn: item.id) }
            } label: {
                switch status {
                case .notLoggedIn:
                    StatusLabel(text: "Waiting for its first login", symbol: "person.crop.circle.badge.questionmark")
                case .loginExpired:
                    StatusLabel(text: "The login has expired", symbol: "key.slash", tone: .warning)
                default:
                    if let other = app.accounts.duplicates[item.id] {
                        StatusLabel(
                            text: "Same login as \(app.names.name(slug: other)), so both share one limit",
                            symbol: "exclamationmark.triangle.fill", tone: .warning
                        )
                    } else {
                        StatusLabel(text: "Logged in", symbol: "checkmark.circle.fill", tone: .good)
                    }
                }
            }
        } header: {
            Text("Login")
        }
    }

    private func newSessions(_ item: AccountItem) -> some View {
        Section("New sessions") {
            if app.accounts.preferredID == item.id {
                LabeledContent {
                    Text(app.accounts.activeID == item.id ? "In use" : "At its limit")
                } label: {
                    Text("Default account")
                    Text("claude starts this account.")
                }
            } else {
                LabeledContent {
                    Button("Make Default") { Task { await app.makeDefault(item.account) } }
                        .disabled(!item.account.isLoggedIn)
                } label: {
                    Text("Default account")
                    Text(app.names.hidesPrivateData
                        ? "Another account is the default."
                        : "claude starts \(app.accounts.preferredID). This one starts with cswap \(item.id).")
                }
            }
        }
    }

    @ViewBuilder
    private func limits(_ item: AccountItem) -> some View {
        if item.account.isLoggedIn {
            Section {
                if let usage = item.usage {
                    if let five = usage.fiveHour { LimitBar(title: "5-hour", window: five, font: .callout) }
                    if let seven = usage.sevenDay { LimitBar(title: "Weekly", window: seven, font: .callout) }
                    ForEach(usage.scoped, id: \.name) { LimitBar(title: $0.name, window: $0.window, font: .callout) }
                } else {
                    Text("Limits appear once this account has run.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Limits")
            } footer: {
                if let fetched = item.usage?.fetchedAt {
                    Footnote(footnote(item, fetched: fetched))
                }
            }
        }
    }

    private func footnote(_ item: AccountItem, fetched: Date) -> String {
        _ = app.clock.now
        let age = "Checked \(Remaining.age(of: fetched))."
        switch app.status(of: item) {
        case .idle: return age + " Updates when this account runs again."
        case .rateLimited: return age + " Too many checks, trying again later."
        case .offline: return age + " No connection to Anthropic."
        default: return age
        }
    }

    private func desktop(_ item: AccountItem) -> some View {
        let account = item.account
        return Section("Claude Desktop") {
            LabeledContent {
                HStack {
                    if account.desktop?.isRunning == true {
                        Button("Quit") { Task { await app.quitDesktop(account) } }
                    }
                    Button(account.desktop == nil ? "Set Up…" : account.desktop?.isRunning == true ? "Show" : "Open") {
                        Task { await app.openDesktop(account) }
                    }
                    .disabled(!account.isLoggedIn)
                }
            } label: {
                desktopState(account)
            }
            if account.desktop != nil {
                LabeledContent("Profile folder") {
                    Button("Show in Finder") { app.revealDesktopFolder(account) }
                }
            }
        }
    }

    @ViewBuilder
    private func desktopState(_ account: Account) -> some View {
        if let desktop = account.desktop {
            if account.desktopHasForeignLogin {
                StatusLabel(
                    text: "Logged in to an account that isn't in CSwap", symbol: "exclamationmark.triangle.fill", tone: .warning
                )
            } else if !desktop.isLoggedIn {
                StatusLabel(text: "Waiting for its login", symbol: "person.crop.circle.badge.questionmark")
            } else if desktop.isRunning {
                StatusLabel(text: "Open", symbol: "checkmark.circle.fill", tone: .good)
            } else {
                StatusLabel(text: "Closed", symbol: "macwindow")
            }
        } else {
            Text("No window of its own yet")
        }
    }

    private func files(_ item: AccountItem) -> some View {
        let bound = app.folders.rows.filter { $0.binding.slug == item.id }
        return Section("Folders") {
            LabeledContent {
                Button("Show in Finder") { app.revealFolder(item.account) }
            } label: {
                Text("Account folder")
                Text(app.names.path(item.account.seat.configDir.path, home: app.seats.home))
            }
            LabeledContent {
                Button("Choose…") { Task { await app.chooseFolder(for: item.account) } }
                    .disabled(!item.account.isLoggedIn)
            } label: {
                Text("Always used in")
                Text(bound.isEmpty
                    ? "No folder yet"
                    : bound.map { app.names.path($0.binding.path, home: app.seats.home) }.joined(separator: "\n"))
            }
        }
    }

    private func removal(_ item: AccountItem) -> some View {
        Section {
            LabeledContent {
                Button("Remove…", role: .destructive) {
                    Task {
                        if await app.confirmRemoval(of: item.account) { SettingsNavigation.shared.accountPath = [] }
                    }
                }
            } label: {
                Text("Remove account")
                Text("Deletes its folder and login. What it shares with main stays.")
            }
        }
    }
}
