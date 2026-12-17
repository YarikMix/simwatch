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

private enum TestError: Error {
    case unavailable
}
