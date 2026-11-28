import Foundation
import UserNotifications

/// Posts "call detected" / "call ended" notifications and handles the
/// Start Recording action.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    var onStartRecording: ((String) -> Void)?
    var onOpen: (() -> Void)?

    private var center: UNUserNotificationCenter { .current() }
    private static let callCategory = "CALL_DETECTED"
    private static let startAction = "START_RECORDING"

    func setUp() {
        center.delegate = self
        let start = UNNotificationAction(identifier: Self.startAction, title: "Start Recording", options: [.foreground])
        let ignore = UNNotificationAction(identifier: "NOT_NOW", title: "Not Now", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.callCategory, actions: [start, ignore], intentIdentifiers: [], options: []),
        ])
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func callDetected(appID: String, appName: String, eventTitle: String?) {
        let content = UNMutableNotificationContent()
        if let eventTitle {
            content.title = "“\(eventTitle)” is starting"
            content.body = "\(appName) is using your microphone. Start recording?"
        } else {
            content.title = "\(appName) is using your microphone"
            content.body = "Looks like a call. Start recording and Minutes will write up the notes."
        }
        content.sound = .default
        content.categoryIdentifier = Self.callCategory
        content.userInfo = ["app": appID]
        center.add(UNNotificationRequest(identifier: "call-\(appID)", content: content, trigger: nil))
    }

    func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let content = response.notification.request.content
        let category = content.categoryIdentifier
        let appID = content.userInfo["app"] as? String ?? ""
        Task { @MainActor in
            if category == Self.callCategory,
               action == Self.startAction || action == UNNotificationDefaultActionIdentifier {
                self.onStartRecording?(appID)
            } else if action == UNNotificationDefaultActionIdentifier {
                self.onOpen?()
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
