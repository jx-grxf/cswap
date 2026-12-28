import AppKit
@preconcurrency import UserNotifications

/// Tells about a session that stopped at its limit. Off until the user turns
/// it on, and it never moves a session without a click on Continue.
@MainActor
final class LimitNotifier: NSObject, UNUserNotificationCenterDelegate {
    enum Access { case unavailable, notAsked, denied, granted }

    nonisolated private static let category = "session-at-limit"
    nonisolated private static let continueAction = "continue"

    var onContinue: ((String) -> Void)?

    /// The notification center raises an exception outside an app bundle.
    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? .current() : nil

    override init() {
        super.init()
        center?.delegate = self
    }

    func access() async -> Access {
        guard let center else { return .unavailable }
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        default: return .granted
        }
    }

    func requestAccess() async -> Access {
        guard let center else { return .unavailable }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        return await access()
    }

    func notify(_ offer: LimitOffer, id: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = offer.title
        content.body = offer.detail
        Task {
            if let name = offer.targetName {
                // The button names its account, so every offer has its own category.
                content.categoryIdentifier = "\(Self.category)-\(id)"
                let action = UNNotificationAction(identifier: Self.continueAction, title: "Continue with \(name)")
                let category = UNNotificationCategory(
                    identifier: content.categoryIdentifier, actions: [action], intentIdentifiers: []
                )
                let known = await center.notificationCategories()
                center.setNotificationCategories(known.filter { $0.identifier != category.identifier }.union([category]))
            }
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    func withdraw(_ id: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.identifier
        let continues = response.actionIdentifier == Self.continueAction
        await MainActor.run {
            if continues { onContinue?(id) } else { StatusItem.openMenu() }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
