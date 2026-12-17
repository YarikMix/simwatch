import AppKit
import SimWatchCore
import UserNotifications

@MainActor
struct NotificationClient {
    typealias AuthorizationCompletion = @Sendable (NotificationAuthorization) -> Void
    typealias Completion = @Sendable ((any Error)?) -> Void

    let authorization: @MainActor (@escaping AuthorizationCompletion) -> Void
    let requestAuthorization: @MainActor (@escaping Completion) -> Void
    let add: @MainActor (UNNotificationRequest, @escaping Completion) -> Void
}

extension NotificationClient {
    init(center: UNUserNotificationCenter) {
        self.init(
            authorization: { completion in
                center.getNotificationSettings { @Sendable settings in
                    let authorization: NotificationAuthorization
                    switch settings.authorizationStatus {
                    case .authorized, .provisional, .ephemeral: authorization = .authorized
                    case .denied: authorization = .denied
                    case .notDetermined: authorization = .notDetermined
                    @unknown default: authorization = .denied
                    }
                    completion(authorization)
                }
            },
            requestAuthorization: { completion in
                center.requestAuthorization(options: [.alert, .sound]) { @Sendable _, error in
                    completion(error)
                }
            },
            add: { request, completion in
                center.add(request) { @Sendable error in completion(error) }
            }
        )
    }
}

@MainActor
final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    private let client: NotificationClient
    var names: [DeviceID: String] = [:]
    var lastError: String?
    var onOpen: (() -> Void)?

    override convenience init() {
        let center = UNUserNotificationCenter.current()
        self.init(client: NotificationClient(center: center))
        center.delegate = self
    }

    init(client: NotificationClient) {
        self.client = client
        super.init()
    }

    func authorization() async -> NotificationAuthorization {
        await withCheckedContinuation { continuation in
            // Sendable не даёт унаследовать MainActor для системного фонового callback.
            client.authorization { @Sendable authorization in
                continuation.resume(returning: authorization)
            }
        }
    }

    func requestAuthorization() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            client.requestAuthorization { @Sendable error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    func deliver(_ ids: [DeviceID], while canDeliver: @MainActor () -> Bool = { true }) async -> [DeviceID] {
        var delivered: [DeviceID] = []
        lastError = nil
        for id in ids {
            let content = UNMutableNotificationContent()
            content.title = L("alert.title")
            content.body = String(format: L("alert.body"), names[id] ?? L("device.unknown"))
            content.sound = .default
            let request = UNNotificationRequest(identifier: "\(id.udid.uuidString)-\(id.pid)-\(id.startedMicros)", content: content, trigger: nil)
            do {
                guard canDeliver() else { break }
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    client.add(request) { @Sendable error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume() }
                    }
                }
                delivered.append(id)
            } catch {
                lastError = L("notifications.deliveryError")
            }
        }
        return delivered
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
