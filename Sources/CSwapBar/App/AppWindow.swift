import AppKit
import SwiftUI

/// The app's windows. A menu bar app has no window scenes to reopen from
/// AppKit code, and a sheet on the menu would close together with it.
@MainActor
final class AppWindow: NSObject, NSWindowDelegate {
    enum Kind: String {
        case settings = "SettingsWindow"
        case statistics = "StatsWindow"
        case addAccount = "AddAccountWindow"
    }

    private static var open: [Kind: AppWindow] = [:]

    private let kind: Kind
    private let window: NSWindow
    private let onClose: () -> Void

    /// Shows the window, building it when it is not open yet. One without a
    /// `minSize` is a plain dialog that keeps its size.
    static func show<Content: View>(
        _ kind: Kind, title: String, size: NSSize, minSize: NSSize? = nil,
        onClose: @escaping () -> Void = {}, @ViewBuilder content: () -> Content
    ) {
        StatusItem.closeMenu()
        if let existing = open[kind] {
            existing.window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = NSHostingController(rootView: content().environment(AppModel.shared))
        // Windows have a size of their own. One that follows its content
        // loops with the title bar's safe area and ends in an exception.
        controller.sizingOptions = []
        var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
        if minSize != nil { style.formUnion([.resizable, .miniaturizable]) }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        if minSize != nil {
            // Without one, pages that add no toolbar item get a lower title
            // bar and the sidebar jumps between pages.
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
        } else {
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
        }
        window.contentViewController = controller
        window.setContentSize(size)
        window.center()
        if let minSize {
            window.contentMinSize = minSize
            window.setFrameAutosaveName(kind.rawValue)
        }
        let shown = AppWindow(kind: kind, window: window, onClose: onClose)
        window.delegate = shown
        open[kind] = shown
        window.makeKeyAndOrderFront(nil)
        AppActivationPolicy.enter()
    }

    static func close(_ kind: Kind) {
        open[kind]?.window.close()
    }

    private init(kind: Kind, window: NSWindow, onClose: @escaping () -> Void) {
        self.kind = kind
        self.window = window
        self.onClose = onClose
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
        AppActivationPolicy.leave()
        Self.open[kind] = nil
    }
}

@MainActor
enum Windows {
    static func showSettings(_ page: SettingsPage? = nil) {
        if let page { SettingsNavigation.shared.page = page }
        AppWindow.show(
            .settings, title: "Settings", size: NSSize(width: 740, height: 560), minSize: NSSize(width: 680, height: 460)
        ) { SettingsView() }
    }

    static func showStatistics() {
        AppWindow.show(
            .statistics, title: "Statistics", size: NSSize(width: 1000, height: 740), minSize: NSSize(width: 860, height: 560),
            onClose: { StatsModel.shared.stop() }
        ) { StatsView() }
        StatsModel.shared.start()
    }

    /// With `account`, goes straight to the login of an existing account.
    static func showAddAccount(loggingIn account: String? = nil) {
        // An open window belongs to another account's login by now.
        if account != nil { AppWindow.close(.addAccount) }
        AppWindow.show(.addAccount, title: "Add Account", size: NSSize(width: 480, height: 440)) {
            AddAccountView(app: AppModel.shared, loggingIn: account)
        }
    }
}
