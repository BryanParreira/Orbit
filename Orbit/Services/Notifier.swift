import AppKit
import UserNotifications

/// System notifications for things that finish while Orbit is in the background.
/// Only posted when Orbit isn't the active app, and never carries guest content.
@MainActor
enum Notifier {
    private static var requested = false

    static func post(title: String, body: String, identifier: String = UUID().uuidString) {
        guard UserDefaults.standard.object(forKey: PreferenceKey.notifications) as? Bool ?? true,
              !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            if !requested {
                requested = true
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }
}
