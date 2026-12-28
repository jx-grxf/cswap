import CSwapKit
import SwiftUI

/// What needs an explanation: old numbers, a lost login, two accounts with
/// one login, a Desktop window with a stranger's.
struct AccountNotes: View {
    let item: AccountItem
    let status: AccountStatus
    @Environment(AppModel.self) private var app

    private struct Note: Identifiable {
        var text: String
        var symbol: String
        var tone = Tone.neutral
        var id: String { text }
    }

    var body: some View {
        _ = app.clock.now
        let notes = notes
        return Group {
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(notes) { note in
                        StatusLabel(text: note.text, symbol: note.symbol, tone: note.tone)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var notes: [Note] {
        var notes: [Note] = []
        switch status {
        case .ready: break
        case .loading:
            notes.append(Note(text: "Checking limits…", symbol: "arrow.clockwise"))
        case .notLoggedIn:
            notes.append(Note(text: "Log in once in the browser. Claude Code keeps the login from then on.", symbol: "person.crop.circle.badge.questionmark"))
        case .loginExpired:
            notes.append(Note(text: "This login has expired. Log in again to use the account.", symbol: "key.slash", tone: .warning))
        case let .full(limit, until):
            let back = Remaining.text(until: until).map { " Room again in \($0)." } ?? ""
            notes.append(Note(text: "At its \(limit).\(back)", symbol: "xmark.octagon.fill", tone: .critical))
        case let .idle(since):
            guard let since else {
                notes.append(Note(text: "Limits appear once this account has run.", symbol: "moon.zzz.fill"))
                break
            }
            guard since.timeIntervalSinceNow < -30 * 60 else { break }
            notes.append(Note(text: "Limits from \(Remaining.age(of: since)). They update when this account runs again.", symbol: "moon.zzz.fill"))
        case let .rateLimited(since):
            notes.append(Note(text: "\(from(since))Too many checks, trying again later.", symbol: "clock.arrow.circlepath"))
        case let .offline(since):
            notes.append(Note(text: "\(from(since))No connection to Anthropic, trying again.", symbol: "wifi.slash"))
        }
        if let other = app.accounts.duplicates[item.id] {
            notes.append(Note(
                text: "Same login as \(app.names.name(slug: other)), so both share one limit. Log in again with another account.",
                symbol: "exclamationmark.triangle.fill", tone: .warning
            ))
        }
        if app.preferences.showsDesktop, let desktop = item.account.desktop {
            if item.account.desktopHasForeignLogin {
                notes.append(Note(
                    text: "Claude Desktop is logged in to an account that isn't in CSwap. Log out there and log in with this one.",
                    symbol: "exclamationmark.triangle.fill", tone: .warning
                ))
            } else if !desktop.isLoggedIn {
                notes.append(Note(text: "Claude Desktop is waiting for its login.", symbol: "macwindow.badge.plus"))
            }
        }
        return notes
    }

    private func from(_ since: Date?) -> String {
        since.map { "Limits from \(Remaining.age(of: $0)). " } ?? ""
    }
}

struct SessionList: View {
    let item: AccountItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let sessions = item.account.sessions
        VStack(alignment: .leading, spacing: 4) {
            Text(sessions.count == 1 ? "1 running session" : "\(sessions.count) running sessions")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach(sessions) { SessionRow(session: $0, account: item.account) }
        }
    }
}

private struct SessionRow: View {
    let session: RunningSession
    let account: Account
    @Environment(AppModel.self) private var app

    private var folder: String? {
        guard !app.names.hidesPrivateData, let cwd = session.cwd else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name == session.title ? nil : name
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            Image(systemName: session.isBusy ? "ellipsis.circle.fill" : "pause.circle")
                .foregroundStyle(session.isBusy ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Group {
                if let folder {
                    NameWithDetail {
                        Text(app.names.session(session))
                    } detail: {
                        Text(folder).foregroundStyle(.secondary)
                    }
                } else {
                    Text(app.names.session(session)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .help(session.cwd.map { app.names.path($0, home: app.seats.home) } ?? "")
            Text(session.isBusy ? "Working" : "Waiting")
                .font(.caption)
                .foregroundStyle(.secondary)
            MoveControl(session: session, account: account)
        }
        .font(.callout)
        .padding(.leading, Theme.Space.s)
        .padding(.trailing, 6)
        .frame(minHeight: 30)
        .background(Theme.rowFill, in: .rect(cornerRadius: Theme.rowRadius - 2, style: .continuous))
    }
}

private struct MoveControl: View {
    let session: RunningSession
    let account: Account
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.moving.contains(session.sessionId) {
            ProgressView().controlSize(.mini).frame(width: 46)
        } else {
            let targets = app.moveTargets(from: account)
            if !targets.isEmpty {
                let best = app.bestTarget(from: account)
                Menu {
                    if let best {
                        Section("Most room") { button(best) }
                    }
                    Section("All accounts") {
                        ForEach(targets.filter { $0.id != best?.id }) { button($0) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Move")
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Theme.trackFill, in: .capsule)
                    .contentShape(.capsule)
                }
                // The system's own menu button puts an accent on every row.
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .help(session.isBusy
                    ? "Continue with another account. Stops the reply in progress."
                    : "Continue with another account")
                .accessibilityLabel("Move \(app.names.session(session)) to another account")
            }
        }
    }

    private func button(_ target: Account) -> some View {
        let room = AccountPicker.headroom(app.accounts.item(target.id)?.usage, policy: app.limits.policy)
        let detail = room.map { $0 <= 0 ? "at its limit" : "\(Int($0.rounded()))% left" }
        return Button([app.names.name(target), detail].compactMap { $0 }.joined(separator: ", ")) {
            Task { await app.move(session, to: target) }
        }
    }
}

struct AccountActions: View {
    let item: AccountItem
    let status: AccountStatus
    /// The one prominent button of the menu is here.
    let isMain: Bool
    @Environment(AppModel.self) private var app

    private var isActive: Bool { app.accounts.activeID == item.id }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if status.needsLogin {
                main("Log In…", symbol: "person.badge.key") { Windows.showAddAccount(loggingIn: item.id) }
            } else {
                if !isActive {
                    Button("Use for New Sessions") { Task { await app.makeDefault(item.account) } }
                        .actionStyle()
                }
                main("New Session", symbol: "terminal") { Task { await app.openSession(item.account) } }
                if isActive, showsDesktop { desktopButton }
            }
            Spacer(minLength: 0)
            Menu {
                AccountMenuItems(item: item)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 34, height: 24)
                    .floatingSurface(in: .rect(cornerRadius: 6, style: .continuous))
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More actions for \(app.names.name(item.account))")
        }
    }

    private var showsDesktop: Bool { app.preferences.showsDesktop && app.accounts.isDesktopInstalled }

    @ViewBuilder
    private func main(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) { Label(title, systemImage: symbol) }
        if isMain { button.mainActionStyle() } else { button.actionStyle() }
    }

    private var desktopButton: some View {
        let desktop = item.account.desktop
        return Button {
            Task { await app.openDesktop(item.account) }
        } label: {
            Label("Claude Desktop", systemImage: "macwindow")
        }
        .actionStyle()
        .help(desktop == nil ? "Set up a window for this account" : desktop?.isRunning == true ? "Show its window" : "Open its window")
    }
}

/// The same choices in the row's menu and on a right click.
struct AccountMenuItems: View {
    let item: AccountItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let account = item.account
        if app.accounts.preferredID != item.id {
            Button("Use for New Sessions") { Task { await app.makeDefault(account) } }
                .disabled(!account.isLoggedIn)
        }
        Button("New Session") { Task { await app.openSession(account) } }
            .disabled(!account.isLoggedIn)
        Button("Use in a Folder…") { Task { await app.chooseFolder(for: account) } }
            .disabled(!account.isLoggedIn)
        if app.preferences.showsDesktop, app.accounts.isDesktopInstalled {
            Divider()
            Button(desktopTitle(account.desktop)) { Task { await app.openDesktop(account) } }
                .disabled(!account.isLoggedIn)
            if account.desktop?.isRunning == true {
                Button("Quit Claude Desktop") { Task { await app.quitDesktop(account) } }
            }
        }
        Divider()
        Button(account.isLoggedIn ? "Log In Again…" : "Log In…") { Windows.showAddAccount(loggingIn: item.id) }
        Button("Show Folder in Finder") { app.revealFolder(account) }
        Button("Account Settings…") {
            SettingsNavigation.shared.showAccount(item.id)
            Windows.showSettings(.accounts)
        }
        if !account.seat.isMain {
            Divider()
            Button("Remove Account…", role: .destructive) { Task { await app.confirmRemoval(of: account) } }
        }
    }

    private func desktopTitle(_ desktop: DesktopProfile?) -> String {
        guard let desktop else { return "Set Up Claude Desktop…" }
        return desktop.isRunning ? "Show Claude Desktop" : "Open Claude Desktop"
    }
}
