import CSwapKit
import SwiftUI

struct FoldersPage: View {
    @Environment(AppModel.self) private var app
    @State private var isTargeted = false

    var body: some View {
        Form {
            NoticeSection()
            if !app.accounts.isSetUp {
                Section {
                    LabeledContent {
                        Button("Set Up") { Task { await app.setUp() } }.disabled(app.isSettingUp)
                    } label: {
                        StatusLabel(text: "Needs the terminal commands", symbol: "exclamationmark.triangle.fill", tone: .warning)
                        Text("Without them, claude always starts main.")
                    }
                }
            }
            Section {
                if app.folders.rows.isEmpty {
                    empty
                } else {
                    ForEach(app.folders.rows) { FolderLine(row: $0) }
                }
            } footer: {
                Footnote("claude in one of these folders, or anywhere below it, starts the account chosen here. With folders inside each other the closest one counts. cswap with an account's name still starts that account.")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Folder", systemImage: "plus") { add() }.help("Add Folder")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter(\.hasDirectoryPath)
            for folder in folders { bind(folder) }
            return !folders.isEmpty
        } isTargeted: { isTargeted = $0 }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(.tint, lineWidth: 2)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .task { await app.folders.load() }
    }

    private var empty: some View {
        VStack(spacing: Theme.Space.s) {
            Image(systemName: "folder.badge.person.crop")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("Folders with an account of their own appear here.")
                .foregroundStyle(.secondary)
            Button("Add Folder…") { add() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.xl)
    }

    /// The account a new folder starts with; the row's menu changes it.
    private var suggested: String {
        app.accounts.others.first(where: \.account.isLoggedIn)?.id ?? app.accounts.activeID
    }

    private func add() {
        guard let account = app.accounts.item(suggested)?.account else { return }
        Task { await app.chooseFolder(for: account) }
    }

    private func bind(_ folder: URL) {
        let slug = suggested
        Task { await app.bind(folder, to: slug) }
    }
}

private struct FolderLine: View {
    let row: FoldersModel.Row
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.exists ? "folder" : "questionmark.folder")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(row.exists ? app.names.path(row.binding.path, home: app.seats.home) : "This folder no longer exists")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer()
            Picker("Account", selection: Binding(
                get: { row.binding.slug },
                set: { slug in Task { await app.bind(URL(fileURLWithPath: row.binding.path), to: slug) } }
            )) {
                if app.accounts.item(row.binding.slug) == nil {
                    Text("Removed account").tag(row.binding.slug)
                }
                ForEach(app.accounts.items) { Text(app.names.name($0.account)).tag($0.id) }
            }
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("Account for \(title)")
            Button {
                Task {
                    do { try await app.folders.unbind(row.binding.path) } catch { app.fail(error) }
                }
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove from the list")
            .accessibilityLabel("Remove \(title) from the list")
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        app.names.hidesPrivateData ? "Folder" : (row.binding.path as NSString).lastPathComponent
    }
}
