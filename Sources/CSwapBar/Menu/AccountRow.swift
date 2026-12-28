import CSwapKit
import SwiftUI

/// One line per account; its details open below, so nothing above moves.
struct AccountRow: View {
    let item: AccountItem
    @Binding var isExpanded: Bool
    let isFocused: Bool
    let moveFocus: (Int) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.showsFocus) private var showsFocus
    @State private var isHovering = false

    var body: some View {
        let status = app.status(of: item)
        VStack(alignment: .leading, spacing: 0) {
            line(status)
            if isExpanded {
                details(status)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .background(fill, in: .rect(cornerRadius: Theme.rowRadius, style: .continuous))
        .overlay {
            if isFocused, showsFocus {
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
            }
        }
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : Theme.hover, value: isHovering)
        .contextMenu { AccountMenuItems(item: item) }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.return, .space]) { press in
            if press.modifiers.contains(.command) { use() } else { toggle() }
            return .handled
        }
        .onKeyPress(.downArrow) { moveFocus(1); return .handled }
        .onKeyPress(.upArrow) { moveFocus(-1); return .handled }
        .onKeyPress(.rightArrow) { isExpanded ? .ignored : { toggle(); return .handled }() }
        .onKeyPress(.leftArrow) { isExpanded ? { toggle(); return .handled }() : .ignored }
    }

    private var fill: Color {
        if isExpanded { return Theme.cardFill }
        return isHovering ? Theme.hoverFill : .clear
    }

    private var isActive: Bool { app.accounts.activeID == item.id }

    private func toggle() {
        withAnimation(reduceMotion ? nil : Theme.expand) { isExpanded.toggle() }
    }

    private func use() {
        guard !isActive else { return }
        Task { await app.makeDefault(item.account) }
    }

    // MARK: - Line

    private func line(_ status: AccountStatus) -> some View {
        HStack(spacing: Theme.Space.s) {
            useButton
            Button(action: toggle) {
                HStack(spacing: Theme.Space.s) {
                    title
                    Spacer(minLength: 0)
                    summary(status)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityValue(accessibilitySummary(status))
            .accessibilityHint(isExpanded ? "Hides details" : "Shows details")
        }
        .padding(.horizontal, Theme.Space.s)
        .frame(minHeight: 40)
    }

    /// The avatar doubles as the choice of account, like a radio button.
    private var useButton: some View {
        Button(action: use) {
            AccountAvatar(name: app.names.name(item.account), isActive: isActive)
                .opacity(isHovering && !isActive ? 0 : 1)
                .overlay {
                    if isHovering, !isActive {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(isActive || !item.account.isLoggedIn)
        .help(isActive ? "New sessions use this account" : "Use for new sessions")
        .accessibilityLabel("Use \(app.names.name(item.account)) for new sessions")
    }

    @ViewBuilder
    private var title: some View {
        if let email = app.names.email(item.account) {
            NameWithDetail {
                nameAndState
            } detail: {
                Text(email)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
            }
        } else {
            nameAndState.lineLimit(1)
        }
    }

    private var nameAndState: some View {
        let sessions = item.account.sessions.count
        return HStack(spacing: 6) {
            Text(app.names.name(item.account))
                .fontWeight(.medium)
                .truncationMode(.middle)
            if sessions > 0 {
                Label("\(sessions)", systemImage: "terminal")
                    .labelStyle(TightLabelStyle())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(sessions == 1 ? "1 running session" : "\(sessions) running sessions")
            }
            if hasWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Open for details")
            }
        }
    }

    private var hasWarning: Bool {
        app.accounts.duplicates[item.id] != nil
            || (app.preferences.showsDesktop && item.account.desktopHasForeignLogin)
    }

    @ViewBuilder
    private func summary(_ status: AccountStatus) -> some View {
        switch status {
        case .notLoggedIn:
            StatusLabel(text: "Not logged in", symbol: "person.crop.circle.badge.questionmark").font(.caption)
        case .loginExpired:
            StatusLabel(text: "Login expired", symbol: "key.slash", tone: .warning).font(.caption)
        case .loading:
            ProgressView().controlSize(.mini)
        case let .full(_, until):
            fullLabel(until: until)
        case .idle where item.usage == nil:
            StatusLabel(text: "No limits yet", symbol: "moon.zzz.fill").font(.caption)
        default:
            HStack(spacing: Theme.Space.s) {
                if let stale = staleSymbol(status) {
                    Image(systemName: stale.symbol)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(stale.help)
                        .accessibilityLabel(stale.help)
                }
                if let five = item.usage?.fiveHour { CompactLimit(title: "5h", window: five) }
                if let seven = item.usage?.sevenDay { CompactLimit(title: "7d", window: seven) }
            }
        }
    }

    private func fullLabel(until: Date?) -> some View {
        _ = app.clock.now
        let remaining = Remaining.text(until: until)
        return StatusLabel(
            text: remaining.map { "Full for \($0)" } ?? "At its limit", symbol: "xmark.octagon.fill", tone: .critical
        )
        .font(.caption.monospacedDigit())
    }

    /// Old numbers are marked once they are old enough to mislead.
    private func staleSymbol(_ status: AccountStatus) -> (symbol: String, help: String)? {
        _ = app.clock.now
        switch status {
        case let .idle(since?) where since.timeIntervalSinceNow < -30 * 60:
            return ("moon.zzz.fill", "Not running. Limits from \(Remaining.age(of: since))")
        case .rateLimited:
            return ("clock.arrow.circlepath", "Too many checks, trying again later")
        case .offline:
            return ("wifi.slash", "No connection")
        default:
            return nil
        }
    }

    private var accessibilityTitle: String {
        [app.names.name(item.account), app.names.email(item.account)].compactMap { $0 }.joined(separator: ", ")
    }

    private func accessibilitySummary(_ status: AccountStatus) -> String {
        switch status {
        case .notLoggedIn: return "Not logged in"
        case .loginExpired: return "Login expired"
        case .loading: return "Checking limits"
        case let .full(limit, until):
            return "At its \(limit)" + (Remaining.text(until: until).map { ", room again in \($0)" } ?? "")
        default:
            var parts: [String] = []
            if let five = item.usage?.fiveHour { parts.append("5-hour limit \(Int(five.currentUtilization.rounded())) percent") }
            if let seven = item.usage?.sevenDay { parts.append("weekly limit \(Int(seven.currentUtilization.rounded())) percent") }
            return parts.joined(separator: ", ")
        }
    }

    // MARK: - Details

    private func details(_ status: AccountStatus) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if let usage = item.usage, item.account.isLoggedIn {
                VStack(spacing: 6) {
                    if let five = usage.fiveHour { LimitBar(title: "5-hour", window: five) }
                    if let seven = usage.sevenDay { LimitBar(title: "Weekly", window: seven) }
                    ForEach(usage.scoped, id: \.name) { LimitBar(title: $0.name, window: $0.window) }
                }
            }
            AccountNotes(item: item, status: status)
            if !item.account.sessions.isEmpty { SessionList(item: item) }
            AccountActions(item: item, status: status, isMain: false)
        }
        .padding(.leading, 42)
        .padding(.trailing, Theme.Space.m)
        .padding(.top, 2)
        .padding(.bottom, Theme.Space.m)
    }
}
