import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, accounts, folders, menuBar, updates, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: return "General"
        case .accounts: return "Accounts"
        case .folders: return "Folders"
        case .menuBar: return "Menu Bar"
        case .updates: return "Updates"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .accounts: return "person.2"
        case .folders: return "folder"
        case .menuBar: return "menubar.rectangle"
        case .updates: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle"
        }
    }
}

@MainActor
@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var page = SettingsPage.general {
        didSet { if page != oldValue { accountPath = [] } }
    }
    /// The account shown on the Accounts page, if any.
    var accountPath: [String] = []

    private init() {}

    func showAccount(_ id: String) {
        page = .accounts
        accountPath = [id]
    }
}

enum AppVersion {
    static let number = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
}

struct SettingsView: View {
    @State private var navigation = SettingsNavigation.shared

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding(get: { navigation.page }, set: { if let page = $0 { navigation.page = page } })) {
                ForEach(SettingsPage.allCases) { page in
                    Label(page.title, systemImage: page.symbol).tag(page)
                }
            }
            .listStyle(.sidebar)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 200, ideal: 200, max: 200)
        } detail: {
            NavigationStack(path: $navigation.accountPath) {
                page
                    .navigationTitle(navigation.page.title)
                    .navigationDestination(for: String.self) { AccountPage(id: $0) }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private var page: some View {
        switch navigation.page {
        case .general: GeneralPage()
        case .accounts: AccountsPage()
        case .folders: FoldersPage()
        case .menuBar: MenuBarPage()
        case .updates: UpdatesPage()
        case .about: AboutPage()
        }
    }
}

/// A switch with its explanation below, the way every page words them.
struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title)
            Text(detail)
        }
        .toggleStyle(.switch)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

/// Text below a section. Grouped forms push it to the trailing edge.
struct Footnote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The last action's result inside a settings page.
struct NoticeSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let notice = app.notices.current {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    StatusLabel(
                        text: notice.text,
                        symbol: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        tone: notice.isError ? .warning : .good
                    )
                    Spacer()
                    Button { app.notices.clear() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Dismiss")
                }
            }
        }
    }
}
