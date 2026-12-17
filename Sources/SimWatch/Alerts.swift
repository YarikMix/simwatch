import AppKit
import SimWatchCore
import UserNotifications

@MainActor
final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    var names: [DeviceID: String] = [:]
    var lastError: String?
    var onOpen: (() -> Void)?

    override init() {
        super.init()
        center.delegate = self
    }

    func authorization() async -> NotificationAuthorization {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    func requestAuthorization() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
    }

    func deliver(_ ids: [DeviceID]) async {
        for id in ids {
            let content = UNMutableNotificationContent()
            content.title = L("alert.title")
            content.body = String(format: L("alert.body"), names[id] ?? L("device.unknown"))
            content.sound = .default
            let request = UNNotificationRequest(identifier: "\(id.udid.uuidString)-\(id.pid)-\(id.startedMicros)", content: content, trigger: nil)
            do {
                try await center.add(request)
                lastError = nil
            } catch {
                lastError = L("notifications.deliveryError")
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor [weak self] in self?.onOpen?() }
        }
        completionHandler()
    }
}
