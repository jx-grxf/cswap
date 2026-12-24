import AppKit
import SwiftUI

@MainActor
final class StatsWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: StatsWindowController?

    static func show() {
        if shared == nil {
            shared = StatsWindowController()
        }
        shared?.showWindow(nil)
    }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: CGSize(width: 960, height: 700)),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        window.title = "Statistics"
        window.toolbarStyle = .unified
        window.setFrameAutosaveName("StatsWindow")
        window.minSize = NSSize(width: 820, height: 560)
        window.center()
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: StatsView())
        StatsModel.shared.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        let wasVisible = window?.isVisible == true
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        if wasVisible {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            AppActivationPolicy.enter()
        }
    }

    func windowWillClose(_ notification: Notification) {
        StatsModel.shared.stop()
        AppActivationPolicy.leave()
        Self.shared = nil
    }
}
