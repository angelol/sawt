import Foundation
import UserNotifications

/// Problems and notices for the user (R6.6, N4).
///
/// Every message is shown in the menu bar (warning icon plus the text in the
/// menu) through `onPost`, because notifications can be turned off or never
/// allowed. A macOS notification is posted in addition when allowed.
enum Notifier {
    struct Message {
        let title: String
        let body: String
        /// Open the settings window (e.g. for a missing or rejected API key).
        let openSettings: Bool
    }

    /// Set by the app delegate; called on the main thread.
    static var onPost: ((Message) -> Void)?

    /// UNUserNotificationCenter crashes in a process without an app bundle
    /// (e.g. the binary run directly from a terminal for a self-test).
    private static var available: Bool { Bundle.main.bundleIdentifier != nil }

    static func requestPermission() {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            center.getNotificationSettings { settings in
                Log.info("notifications: authorization \(settings.authorizationStatus.rawValue) (2 = allowed), alerts \(settings.alertSetting.rawValue)\(error.map { ", error: \($0.localizedDescription)" } ?? "")")
            }
        }
    }

    static func post(_ title: String, _ body: String, openSettings: Bool = false) {
        Log.info("message: \(title): \(body)")
        #if DEBUG
        Log.notifications.append(title)
        Log.onNotification?(title)
        #endif
        let message = Message(title: title, body: body, openSettings: openSettings)
        if Thread.isMainThread { onPost?(message) } else { DispatchQueue.main.async { onPost?(message) } }
        guard available else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { Log.info("notification not shown: \(error.localizedDescription)") }
        }
    }
}
