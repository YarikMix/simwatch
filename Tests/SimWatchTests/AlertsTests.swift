import Dispatch
import Foundation
import XCTest
import SimWatchCore
@testable import SimWatch

final class AlertsTests: XCTestCase {
    private let ios = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, pid: 101, startedMicros: 1)
    private let other = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, pid: 102, startedMicros: 1)

    @MainActor
    private func client(authorization: NotificationAuthorization = .authorized, requestFails: Bool = false, firstDeliveryFails: Bool = false) -> NotificationClient {
        var failDelivery = firstDeliveryFails
        return NotificationClient(
            authorization: { completion in
                DispatchQueue.global().async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    completion(authorization)
                }
            },
            requestAuthorization: { completion in
                DispatchQueue.global().async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    completion(requestFails ? TestError.unavailable : nil)
                }
            },
            add: { _, completion in
                let failure = failDelivery
                failDelivery = false
                DispatchQueue.global().async {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    completion(failure ? TestError.unavailable : nil)
                }
            }
        )
    }

    @MainActor
    func testOffMainCallbacksReturnAuthorizationAndDeliveredIdentities() async throws {
        let alerts = Alerts(client: client())
        let authorization = await alerts.authorization()
        XCTAssertEqual(authorization, .authorized)
        try await alerts.requestAuthorization()
        let delivered = await alerts.deliver([ios])
        XCTAssertEqual(delivered, [ios])
        XCTAssertNil(alerts.lastError)
    }

    @MainActor
    func testOffMainRequestFailureReachesCallerWithoutChangingAuthorization() async {
        let alerts = Alerts(client: client(authorization: .denied, requestFails: true))
        do {
            try await alerts.requestAuthorization()
            XCTFail("The authorization request should report the service error")
        } catch {
            XCTAssertTrue(error is TestError)
        }
        let authorization = await alerts.authorization()
        XCTAssertEqual(authorization, .denied)
    }

    @MainActor
    func testBatchStopsWhenSleepGenerationOrPreferenceChangesDuringCallback() async {
        for invalidation in 0..<3 {
            var session = MenuSession(notificationsEnabled: true)
            session.authorization = .authorized
            var sleeping = false
            var generation = 0
            let capturedGeneration = generation
            let submitted = XCTestExpectation(description: "Первое уведомление отправлено")
            var pending: NotificationClient.Completion?
            var requests = 0
            let alerts = Alerts(client: NotificationClient(
                authorization: { $0(.authorized) },
                requestAuthorization: { $0(nil) },
                add: { _, completion in
                    requests += 1
                    if requests == 1 {
                        pending = completion
                        submitted.fulfill()
                    } else { completion(nil) }
                }
            ))
            let ids = [ios, other]
            let task = Task { @MainActor in
                await alerts.deliver(ids, while: {
                    !sleeping && generation == capturedGeneration && session.canNotify
                })
            }
            let readiness = await XCTWaiter.fulfillment(of: [submitted], timeout: 5)
            XCTAssertEqual(readiness, .completed)
            switch invalidation {
            case 0: sleeping = true
            case 1: generation += 1 // Сон и пробуждение до ответа сервиса.
            default: session.notificationsEnabled = false
            }
            pending?(nil)
            let accepted = await task.value
            XCTAssertEqual(accepted, [ios])
            XCTAssertEqual(requests, 1)
            var monitor = Monitor()
            let sample = Snapshot(devices: ids.map {
                Device(id: $0, name: "Test iPhone", os: "iOS", window: .absent)
            }, issues: [])
            _ = monitor.update(sample, awakeSeconds: 0, resumed: false)
            _ = monitor.update(sample, awakeSeconds: 300, resumed: false)
            monitor.acknowledgeDelivery(accepted)
            XCTAssertEqual(monitor.update(sample, awakeSeconds: 315, resumed: false), [other])
        }
    }

    @MainActor
    func testManualAuthorizationRecoveryClearsOnlyNotificationRequestError() async {
        for unrelated in [Optional<String>.none, "login.error", "actions.error.command"] {
            let permission = TestPermission()
            let alerts = Alerts(client: NotificationClient(
                authorization: { $0(permission.authorization) },
                requestAuthorization: { $0(TestError.unavailable) },
                add: { _, completion in completion(nil) }
            ))
            let app = AppDelegate(alerts: alerts)
            app.session.notificationsEnabled = true
            app.settingsError = unrelated
            await app.requestNotificationAuthorization()
            XCTAssertNotNil(app.notificationRequestError)
            permission.authorization = .authorized
            await app.refreshPreferences()
            XCTAssertNil(app.notificationRequestError)
            XCTAssertEqual(app.settingsError, unrelated)
            await app.refreshPreferences()
            XCTAssertNil(app.notificationRequestError)
            XCTAssertEqual(app.settingsError, unrelated)
        }
    }

    @MainActor
    func testFailedDeliveryIsRetriedWithoutRepeatingSuccessfulDevice() async {
        let alerts = Alerts(client: client(firstDeliveryFails: true))
        var monitor = Monitor()
        let sample = Snapshot(devices: [ios, other].map {
            Device(id: $0, name: "Test iPhone", os: "iOS", window: .absent)
        }, issues: [])
        XCTAssertEqual(monitor.update(sample, awakeSeconds: 0, resumed: false), [])
        let due = monitor.update(sample, awakeSeconds: 300, resumed: false)
        let first = await alerts.deliver(due)
        XCTAssertEqual(first, [other])
        XCTAssertNotNil(alerts.lastError)
        monitor.acknowledgeDelivery(first)
        let retry = monitor.update(sample, awakeSeconds: 315, resumed: false)
        XCTAssertEqual(retry, [ios])
        let second = await alerts.deliver(retry)
        XCTAssertEqual(second, [ios])
        XCTAssertNil(alerts.lastError)
        monitor.acknowledgeDelivery(second)
        XCTAssertEqual(monitor.update(sample, awakeSeconds: 330, resumed: false), [])
    }
}

@MainActor
private final class TestPermission {
    var authorization = NotificationAuthorization.denied
}

private enum TestError: Error {
    case unavailable
}
