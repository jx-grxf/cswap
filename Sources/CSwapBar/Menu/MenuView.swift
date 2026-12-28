import CSwapKit
import SwiftUI

struct MenuView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var contentHeight: CGFloat = 0
    @FocusState private var focus: MenuFocus?
    /// The window focuses a row as it opens; a ring there only helps once
    /// the keyboard is in use.
    @State private var usesKeyboard = false

    private var hasSearch: Bool { app.accounts.items.count >= Theme.searchThreshold }
    /// The tallest the list gets, less on small displays.
    private var listHeight: CGFloat {
        min(Theme.menuListHeight, (NSScreen.main?.visibleFrame.height ?? 900) - 220)
    }
    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(spacing: 0) {
            MenuHeader()
            if hasSearch {
                SearchField(query: $query, focus: $focus) { focusFirstRow() }
            }
            Divider()
            content
                .background(ContentBase())
            if let notice = app.notices.current {
                Divider()
                NoticeRow(notice: notice)
            }
            Divider()
            MenuFooter()
        }
        .frame(width: Theme.menuWidth)
        // The system's secondary gray gets too faint on the menu's glass.
        .foregroundStyle(Color.primary, Color.primary.opacity(0.64), Color.primary.opacity(0.4))
        .background(GeometryReader { MenuWindowSizer(contentHeight: $0.size.height) })
        .background(shortcuts)
        .environment(\.showsFocus, usesKeyboard)
        .onKeyPress(keys: [.upArrow, .downArrow, .tab], phases: .down) { _ in
            usesKeyboard = true
            return .ignored
        }
        .task { app.menuOpened() }
        .onDisappear {
            usesKeyboard = false
            query = ""
        }
        .onChange(of: hasSearch) { _, shown in if !shown { query = "" } }
    }

    // MARK: - List

    @ViewBuilder
    private var content: some View {
        if !app.accounts.hasLoaded {
            ProgressView("Reading accounts…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 160)
        } else if hasSearch {
            // A fixed height: the menu neither jumps while typing nor lays
            // out a hundred rows to measure them.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.Space.l) { sections }
                    .padding(Theme.Space.m)
            }
            .frame(height: listHeight)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) { sections }
                    .padding(Theme.Space.m)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 80), listHeight))
        }
    }

    @ViewBuilder
    private var sections: some View {
        if trimmedQuery.isEmpty {
            if !app.limits.pending.isEmpty { LimitOffers() }
            if !app.accounts.isSetUp { SetupCard() }
            if let active = app.accounts.active { ActiveSection(item: active) }
            OthersSection(items: app.accounts.others, expanded: $expanded, focus: $focus)
        } else {
            SearchResults(items: matches, query: trimmedQuery, expanded: $expanded, focus: $focus)
        }
    }

    private var matches: [AccountItem] {
        let names = app.names
        return app.accounts.items.filter { item in
            names.name(item.account).localizedCaseInsensitiveContains(trimmedQuery)
                || names.email(item.account)?.localizedCaseInsensitiveContains(trimmedQuery) == true
        }
    }

    // MARK: - Keyboard

    private func focusFirstRow() {
        let rows = trimmedQuery.isEmpty ? app.accounts.others : matches
        if let first = rows.first { focus = .row(first.id) }
    }

    /// Shortcuts without a button of their own in the menu.
    private var shortcuts: some View {
        Group {
            Button("Find") { focus = .search }.keyboardShortcut("f")
            Button("Close") {
                if query.isEmpty { StatusItem.closeMenu() } else { query = "" }
            }
            .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var showsFocus = false
}

enum MenuFocus: Hashable {
    case search
    case row(String)
}

/// The menu's window is glass. Numbers and small text over a busy desktop
/// need more ground than that, so only header and footer show it.
private struct ContentBase: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : 0.8)
    }
}

// MARK: - Chrome

private struct MenuHeader: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("CSwap").font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 0) {
                refreshButton
                SymbolButton(title: "Add Account", symbol: "plus") { Windows.showAddAccount() }
                    .keyboardShortcut("n")
            }
            .padding(2)
            .floatingSurface(in: .capsule)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        _ = app.clock.now
        if app.usage.isRefreshing { return "Checking limits…" }
        guard let fetched = app.accounts.active?.usage?.fetchedAt else {
            let count = app.accounts.items.count
            return count == 1 ? "1 account" : "\(count) accounts"
        }
        return "Limits checked \(Remaining.age(of: fetched))"
    }

    private var refreshButton: some View {
        SymbolButton(title: "Check Limits Now", symbol: "arrow.clockwise") {
            Task { await app.refreshUsage(force: true) }
        }
        .opacity(app.usage.isRefreshing ? 0 : 1)
        .overlay { if app.usage.isRefreshing { ProgressView().controlSize(.small) } }
        .disabled(app.usage.isRefreshing)
        .keyboardShortcut("r")
    }
}

private struct SearchField: View {
    @Binding var query: String
    var focus: FocusState<MenuFocus?>.Binding
    let moveDown: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Name or email", text: $query)
                .textFieldStyle(.plain)
                .focused(focus, equals: .search)
                .onKeyPress(.downArrow) { moveDown(); return .handled }
                .accessibilityLabel("Search accounts")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.rowFill, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.hairline))
        .padding(.horizontal, Theme.Space.m)
        .padding(.bottom, 10)
    }
}

private struct NoticeRow: View {
    let notice: Notices.Notice
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(notice.isError ? Color.orange : .green)
                .accessibilityLabel(notice.isError ? "Problem" : "Done")
            Text(notice.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { app.notices.clear() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct MenuFooter: View {
    @Environment(AppModel.self) private var app
    @State private var updates = UpdateService.shared

    var body: some View {
        HStack(spacing: 2) {
            FooterButton(title: "Statistics", symbol: "chart.bar") { Windows.showStatistics() }
                .keyboardShortcut("s")
            FooterButton(title: "Settings", symbol: "gearshape") { Windows.showSettings() }
                .keyboardShortcut(",")
            Spacer()
            if let version = updates.availableUpdateVersion {
                Button("Update to \(version)") { updates.checkForUpdates() }
                    .controlSize(.small)
                    .actionStyle()
            }
            SymbolButton(
                title: app.preferences.hidesPrivateData ? "Show Names and Addresses" : "Hide Names and Addresses",
                symbol: app.preferences.hidesPrivateData ? "eye.slash.fill" : "eye",
                isOn: app.preferences.hidesPrivateData
            ) { app.togglePrivateData() }
            SymbolButton(title: "Quit CSwap", symbol: "power") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .padding(.horizontal, Theme.Space.s)
        .padding(.vertical, 7)
    }
}

private struct FooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(TightLabelStyle())
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(isHovering ? Theme.hoverFill : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

/// MenuBarExtra's window grows with its content but does not shrink again;
/// the menu then floats centered in a window that is too tall. Keep the
/// height pinned to the content, anchored below the menu bar.
private struct MenuWindowSizer: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let height = contentHeight
        DispatchQueue.main.async {
            guard let window = view.window, height > 0 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            guard abs(content.height - height) > 0.5 else { return }
            let target = NSRect(x: content.minX, y: content.maxY - height, width: content.width, height: height)
            window.setFrame(window.frameRect(forContentRect: target), display: true)
        }
    }
}
