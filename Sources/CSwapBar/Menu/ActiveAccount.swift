import CSwapKit
import SwiftUI

/// The account new sessions use: large limits, its sessions, its actions.
struct ActiveSection: View {
    let item: AccountItem
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title: "New sessions use") {
                if app.accounts.items.count > 1 {
                    Button {
                        Task { await app.makeBestDefault() }
                    } label: {
                        Label("Best Quota", systemImage: "wand.and.stars").labelStyle(TightLabelStyle())
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.tint)
                    .help("Use the account with the most room for new sessions")
                }
            }
            card
        }
    }

    private var card: some View {
        let account = item.account
        let status = app.status(of: item)
        return VStack(alignment: .leading, spacing: Theme.Space.m) {
            header(account)
            if app.accounts.isAvoidingDefault, let preferred = app.accounts.preferred {
                standIn(for: preferred)
            }
            if account.isLoggedIn { limits }
            AccountNotes(item: item, status: status)
            if !account.sessions.isEmpty { SessionList(item: item) }
            AccountActions(item: item, status: status, isMain: app.limits.pending.isEmpty && app.accounts.isSetUp)
        }
        .padding(14)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hairline)
        )
        .contextMenu { AccountMenuItems(item: item) }
    }

    private func header(_ account: Account) -> some View {
        HStack(spacing: 10) {
            AccountAvatar(name: app.names.name(account), isActive: true, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(app.names.name(account))
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let plan = account.planLabel { PlanBadge(plan: plan) }
                }
                Text(app.names.email(account) ?? "Not logged in")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if app.accounts.isAvoidingDefault {
                StatusLabel(text: "For now", symbol: "arrow.uturn.backward.circle.fill", tone: .warning).font(.callout)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func standIn(for preferred: AccountItem) -> some View {
        _ = app.clock.now
        let name = app.names.name(preferred.account)
        let text: String
        switch app.status(of: preferred) {
        case let .full(limit, until):
            text = "\(name) is at its \(limit)."
                + (Remaining.text(until: until).map { " New sessions go back to it in \($0)." } ?? "")
        case .notLoggedIn, .loginExpired:
            text = "\(name) needs a new login. New sessions go back to it afterwards."
        default:
            text = "New sessions go back to \(name) once it has room."
        }
        return HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Space.s)
            Button("Keep \(app.names.name(item.account))") {
                Task { await app.makeDefault(item.account) }
            }
            .controlSize(.small)
            .actionStyle()
            .help("Make this account the default instead")
        }
    }

    @ViewBuilder
    private var limits: some View {
        if let usage = item.usage {
            let policy = app.limits.policy
            HStack(spacing: Theme.Space.s) {
                if let five = usage.fiveHour { LimitDial(title: "5-hour", window: five, threshold: threshold) }
                if let seven = usage.sevenDay { LimitDial(title: "Weekly", window: seven, threshold: threshold) }
            }
            // A model's own limit matters when the user picked it or when it
            // is about to block before the weekly one.
            let scoped = usage.scoped.filter { policy.counts($0) || $0.window.currentUtilization >= 75 }
            if !scoped.isEmpty {
                VStack(spacing: 6) {
                    ForEach(scoped, id: \.name) { LimitBar(title: $0.name, window: $0.window) }
                }
            }
        }
    }

    private var threshold: Double? {
        let settings = app.limits.settings
        return settings.switchesAtLimit && settings.limits.threshold < 99 ? settings.limits.threshold : nil
    }
}
