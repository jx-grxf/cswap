import CSwapKit
import SwiftUI

struct SectionTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, Theme.Space.xs)
    }
}

/// Sessions waiting at their limit come before everything else.
struct LimitOffers: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: Theme.Space.s) {
            ForEach(app.limits.pending) { event in
                LimitOfferCard(event: event)
            }
        }
    }
}

private struct LimitOfferCard: View {
    let event: LimitEvent
    @Environment(AppModel.self) private var app

    var body: some View {
        _ = app.clock.now
        let offer = app.limitOffer(for: event)
        let isMoving = app.moving.contains(event.sessionID)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hourglass")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(offer.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(offer.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let name = offer.targetName {
                    Button {
                        Task { await app.continueSession(event) }
                    } label: {
                        Text(isMoving ? "Continuing…" : "Continue with \(name)")
                    }
                    .mainActionStyle()
                    .disabled(isMoving)
                }
            }
            Spacer(minLength: 0)
            Button {
                Task { await app.dismiss(event) }
            } label: {
                Image(systemName: "xmark").padding(4).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Leave this session where it is")
            .accessibilityLabel("Dismiss")
        }
        .padding(Theme.Space.m)
        .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

struct SetupCard: View {
    @Environment(AppModel.self) private var app

    /// A waiting session has the one prominent button before this.
    @ViewBuilder
    private var button: some View {
        let button = Button(app.isSettingUp ? "Setting Up…" : "Set Up") { Task { await app.setUp() } }
        if app.limits.pending.isEmpty { button.mainActionStyle() } else { button.actionStyle() }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "terminal")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up the terminal once").font(.body.weight(.semibold))
                    Text("Adds the cswap and /swap commands and one line to your shell's startup file, so claude starts the account chosen here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                button.disabled(app.isSettingUp)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.m)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

struct OthersSection: View {
    let items: [AccountItem]
    @Binding var expanded: Set<String>
    var focus: FocusState<MenuFocus?>.Binding

    var body: some View {
        if items.isEmpty {
            AddAnotherCard()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                SectionTitle(title: items.count == 1 ? "Other account" : "\(items.count) other accounts") {}
                AccountRows(items: items, expanded: $expanded, focus: focus)
            }
        }
    }
}

struct SearchResults: View {
    let items: [AccountItem]
    let query: String
    @Binding var expanded: Set<String>
    var focus: FocusState<MenuFocus?>.Binding

    var body: some View {
        if items.isEmpty {
            Text("No account matches \u{201C}\(query)\u{201D}.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        } else {
            AccountRows(items: items, expanded: $expanded, focus: focus)
        }
    }
}

private struct AccountRows: View {
    let items: [AccountItem]
    @Binding var expanded: Set<String>
    var focus: FocusState<MenuFocus?>.Binding

    var body: some View {
        // Lazy only pays off with many rows, and guesses heights while few.
        if items.count >= Theme.searchThreshold {
            LazyVStack(spacing: 2) { rows }
        } else {
            VStack(spacing: 2) { rows }
        }
    }

    private var rows: some View {
        ForEach(items) { item in
            AccountRow(
                item: item,
                isExpanded: Binding(
                    get: { expanded.contains(item.id) },
                    set: { if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } }
                ),
                isFocused: focus.wrappedValue == .row(item.id),
                moveFocus: { move(from: item.id, by: $0) }
            )
            .focused(focus, equals: .row(item.id))
        }
    }

    private func move(from id: String, by step: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let target = index + step
        if items.indices.contains(target) {
            focus.wrappedValue = .row(items[target].id)
        } else if target < 0 {
            focus.wrappedValue = .search
        }
    }
}

private struct AddAnotherCard: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add a second account").font(.body.weight(.medium))
                Text("It keeps its own login and takes over when this one is at its limit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.s)
            Button("Add…") { Windows.showAddAccount() }
                .actionStyle()
        }
        .padding(Theme.Space.m)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}
