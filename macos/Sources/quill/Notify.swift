import Foundation
import UserNotifications

/// Best-effort user-visible notification.
func notifyUser(title: String, body: String) {
    guard Notifier.available else { return }
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
}

/// Asks for permission once and shows notifications while the app is in front.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = Notifier()
    /// The notification center only works from an app bundle.
    static let available = Bundle.main.bundleURL.pathExtension == "app"

    func prepare() {
        guard Self.available else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
