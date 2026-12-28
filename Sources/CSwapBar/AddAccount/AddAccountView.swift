import CSwapKit
import SwiftUI

struct AddAccountView: View {
    @State private var model: AddAccountModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(app: AppModel, loggingIn account: String?) {
        _model = State(initialValue: AddAccountModel(app: app, loggingIn: account))
    }

    var body: some View {
        VStack(spacing: 0) {
            // A login that already exists here is not a finished one.
            StepIndicator(step: model.duplicate == nil ? model.step : min(model.step, .login), isExisting: model.isExisting)
                .padding(.top, 14)
                .padding(.bottom, Theme.Space.xl)
            Group {
                switch model.step {
                case .name: NameStep(model: model)
                case .login: LoginStep(model: model)
                case .done: DoneStep(model: model)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .top)
            .transition(.opacity)
        }
        .padding(.horizontal, Theme.Space.xxl)
        .padding(.bottom, Theme.Space.xl)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? nil : Theme.expand, value: model.step)
        .task(id: model.step) { await model.watchForLogin() }
    }

    static func close() { AppWindow.close(.addAccount) }
}

private struct StepIndicator: View {
    let step: AddAccountModel.Step
    let isExisting: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            ForEach(AddAccountModel.Step.allCases, id: \.self) { item in
                if item != .name || !isExisting {
                    label(item)
                    if item != .done {
                        Rectangle().fill(Theme.trackFill).frame(width: 28, height: 1)
                    }
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(step.rawValue + (isExisting ? 0 : 1)) of \(isExisting ? 2 : 3): \(title(step))")
    }

    private func title(_ step: AddAccountModel.Step) -> String {
        switch step {
        case .name: return "Name"
        case .login: return "Log in"
        case .done: return "Done"
        }
    }

    private func label(_ item: AddAccountModel.Step) -> some View {
        let isPast = item.rawValue < step.rawValue || step == .done
        let number = item.rawValue + (isExisting ? 0 : 1)
        return HStack(spacing: 5) {
            Image(systemName: isPast ? "checkmark.circle.fill" : "\(number).circle\(item == step ? ".fill" : "")")
                .foregroundStyle(item == step || isPast ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(title(item))
                .fontWeight(item == step ? .semibold : .regular)
                .foregroundStyle(item == step ? .primary : .secondary)
        }
    }
}

private struct StepHeader: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Name

private struct NameStep: View {
    @Bindable var model: AddAccountModel
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            StepHeader(
                title: "Name the account",
                text: "It gets its own login. Settings, skills, plugins, memory and transcripts are shared with your main account."
            )

            VStack(alignment: .leading, spacing: 5) {
                Text("Name").font(.callout.weight(.medium))
                TextField("Name", text: $model.name, prompt: Text("work"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($isNameFocused)
                    .onSubmit { create() }
                nameNote.font(.caption)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Email, optional").font(.callout.weight(.medium))
                TextField("Email", text: $model.email, prompt: Text(verbatim: "you@company.com"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .textContentType(.emailAddress)
                    .onSubmit { create() }
                if let account = model.accountWithEmail {
                    StatusLabel(
                        text: "\(model.app.names.name(account)) is already logged in with this address. Both would share one limit.",
                        symbol: "exclamationmark.triangle.fill", tone: .warning
                    )
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Filled in on the login page, and checked afterwards.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel") { AddAccountView.close() }
                    .keyboardShortcut(.cancelAction)
                    .actionStyle()
                Button(model.isCreating ? "Creating…" : "Create and Log In") { create() }
                    .keyboardShortcut(.defaultAction)
                    .mainActionStyle()
                    .disabled(model.nameProblem != nil || model.name.isEmpty || model.isCreating)
            }
            .controlSize(.large)
        }
        .task {
            await model.suggestName()
            isNameFocused = true
        }
        .task(id: model.name) { await model.checkName() }
    }

    @ViewBuilder
    private var nameNote: some View {
        if model.name.isEmpty {
            Text("Lowercase letters, numbers and dashes.").foregroundStyle(.secondary)
        } else if let problem = model.nameProblem {
            StatusLabel(text: problem, symbol: "xmark.circle.fill", tone: .critical)
        } else {
            StatusLabel(text: "Start it in a terminal with cswap \(model.name)", symbol: "checkmark.circle.fill", tone: .good)
        }
    }

    private func create() {
        Task { await model.create() }
    }
}

// MARK: - Login

private struct LoginStep: View {
    let model: AddAccountModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            StepHeader(
                title: "Log in to \(model.shownName)",
                text: "The browser logs in the claude.ai account it is signed in to. For another one, switch there first or open the link from the terminal in a private window."
            )

            // Seconds count up, so this can't use the app's minute clock.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(spacing: Theme.Space.l) {
                    progress(elapsed: elapsed(at: context.date))
                    Spacer(minLength: 0)
                    buttons(needsRetry: model.loginProblem != nil || elapsed(at: context.date) >= AddAccountModel.patience)
                }
            }
        }
    }

    private func elapsed(at now: Date) -> TimeInterval {
        model.loginStarted.map { max(0, now.timeIntervalSince($0)) } ?? 0
    }

    /// Opening the login again becomes the main action once it is the answer.
    private func buttons(needsRetry: Bool) -> some View {
            HStack {
                if !model.isExisting {
                    Button("Remove Account") {
                        Task {
                            await model.discard()
                            AddAccountView.close()
                        }
                    }
                    .actionStyle()
                }
                Spacer()
                Button(model.isExisting ? "Cancel" : "Finish Later") { AddAccountView.close() }
                    .keyboardShortcut(.cancelAction)
                    .actionStyle()
                    .help(model.isExisting ? "" : "The account stays in the menu, where you can log it in")
                let retry = Button("Open Login Again") { Task { await model.openLogin() } }
                if needsRetry { retry.mainActionStyle() } else { retry.actionStyle() }
            }
            .controlSize(.large)
    }

    private func progress(elapsed: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            if !model.isExisting {
                row("Account created", state: .done)
            }
            if let problem = model.loginProblem {
                row("The login didn't open", detail: problem, state: .failed)
            } else if model.loginStarted == nil {
                row("Opening the login…", state: .active)
            } else {
                row("Login opened in a terminal window", state: .done)
                row(
                    "Waiting for the login",
                    detail: elapsed < AddAccountModel.patience
                        ? "This window goes on by itself."
                        : "Nothing has arrived yet. The terminal shows the link, asks for a code or names the error. If its window is gone, open the login again.",
                    state: .active,
                    trailing: Duration.seconds(elapsed.rounded(.down)).formatted(.time(pattern: .minuteSecond))
                )
            }
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private enum RowState { case done, active, failed }

    private func row(_ title: String, detail: String? = nil, state: RowState, trailing: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                case .active: ProgressView().controlSize(.small)
                }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let trailing {
                Text(trailing)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Done

private struct DoneStep: View {
    let model: AddAccountModel
    @State private var started = false
    @State private var folder = false

    private var app: AppModel { model.app }

    var body: some View {
        if let item = model.item {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if let other = model.duplicate {
                    duplicate(item.account, of: other)
                } else {
                    finished(item)
                }
            }
        }
    }

    private func duplicate(_ account: Account, of other: Account) -> some View {
        Group {
            StepHeader(
                title: "That is \(app.names.name(other)) again",
                text: "The browser was signed in as \(app.names.email(account) ?? "the same account"), which \(app.names.name(other)) already uses. Both would share one limit."
            )
            StatusLabel(
                text: "Switch the account on claude.ai or use a private window, then log in again.",
                symbol: "exclamationmark.triangle.fill", tone: .warning
            )
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                if !model.isExisting {
                    Button("Remove \(app.names.name(account))") {
                        Task {
                            await model.discard()
                            AddAccountView.close()
                        }
                    }
                    .actionStyle()
                }
                Spacer()
                Button("Keep Both") { AddAccountView.close() }
                    .keyboardShortcut(.cancelAction)
                    .actionStyle()
                Button("Log In Again") { model.logInAgain() }
                    .keyboardShortcut(.defaultAction)
                    .mainActionStyle()
            }
            .controlSize(.large)
        }
    }

    private func finished(_ item: AccountItem) -> some View {
        let account = item.account
        let name = app.names.name(account)
        return Group {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                StepHeader(title: "\(name) is logged in", text: app.names.email(account) ?? "")
                if let plan = account.planLabel { PlanBadge(plan: plan) }
            }
            if let actual = model.unexpectedEmail {
                StatusLabel(
                    text: "The browser was signed in as \(actual), not with the address you typed.",
                    symbol: "exclamationmark.triangle.fill", tone: .warning
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                NextAction(
                    title: "Use it for new sessions", detail: "claude starts \(name) from now on.",
                    symbol: "arrow.right.circle", button: "Use", isDone: app.accounts.preferredID == item.id
                ) { await app.makeDefault(account) }
                Divider().padding(.leading, 44)
                NextAction(
                    title: "Start a session", detail: "Opens Claude Code with it in a terminal.",
                    symbol: "terminal", button: "Start", isDone: started
                ) {
                    await app.openSession(account)
                    started = true
                }
                Divider().padding(.leading, 44)
                NextAction(
                    title: "Use it in a folder", detail: "claude in that folder always starts \(name).",
                    symbol: "folder", button: "Choose…", isDone: folder
                ) { if await app.chooseFolder(for: account) { folder = true } }
                if !app.accounts.isSetUp {
                    Divider().padding(.leading, 44)
                    NextAction(
                        title: "Set up the terminal", detail: "Needed for the cswap and /swap commands.",
                        symbol: "wrench.and.screwdriver", button: "Set Up", isDone: false
                    ) { await app.setUp() }
                }
            }
            .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
            if let notice = app.notices.current, notice.isError {
                StatusLabel(text: notice.text, symbol: "exclamationmark.triangle.fill", tone: .warning)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { AddAccountView.close() }
                    .keyboardShortcut(.defaultAction)
                    .mainActionStyle()
            }
            .controlSize(.large)
        }
    }
}

private struct NextAction: View {
    let title: String
    let detail: String
    let symbol: String
    let button: String
    let isDone: Bool
    let action: () async -> Void
    @State private var isRunning = false

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Space.s)
            if isDone {
                Image(systemName: "checkmark")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Done")
                    .frame(minWidth: 40)
            } else {
                Button(button) {
                    Task {
                        isRunning = true
                        await action()
                        isRunning = false
                    }
                }
                .actionStyle()
                .disabled(isRunning)
                .accessibilityLabel("\(button): \(title)")
            }
        }
        .padding(.horizontal, Theme.Space.m)
        .padding(.vertical, 9)
    }
}
