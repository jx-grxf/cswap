import ServiceManagement
import SwiftUI

@main
struct CSwapBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(AppModel.shared)
        } label: {
            MenuBarLabel(app: AppModel.shared)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, no main window.
        NSApp.setActivationPolicy(.accessory)
        AppModel.shared.start()
        _ = UpdateService.shared
        launchAtLoginOnce()
    }

    /// The default account and its limits live in the menu bar, so start
    /// with the Mac once. Turning it off in Settings sticks.
    private func launchAtLoginOnce() {
        let key = "didEnableLaunchAtLogin"
        // Development builds run from the build folder; don't register those.
        guard !UserDefaults.standard.bool(forKey: key),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: key)
        if SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
    }
}
