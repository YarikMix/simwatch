import Foundation
import XCTest
import SimWatchCore

final class MonitorTests: XCTestCase {
    private let ios = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, pid: 101, startedMicros: 1)
    private let other = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, pid: 102, startedMicros: 1)

    private func device(_ id: DeviceID, _ window: WindowState = .absent) -> Device {
        Device(id: id, name: "Test iPhone", os: "iOS", window: window)
    }

    private func sample(_ devices: [Device], issues: [String] = []) -> Snapshot {
        Snapshot(devices: devices, issues: issues)
    }

    func testEpisode() {
        var monitor = Monitor()
        func alerts(at time: Double, window: WindowState = .absent) -> [DeviceID] {
            monitor.update(sample([device(ios, window)]), awakeSeconds: time, resumed: false)
        }
        XCTAssertEqual(alerts(at: 0), [])
        XCTAssertEqual(alerts(at: 299), [])
        XCTAssertEqual(alerts(at: 300), [ios])
        XCTAssertEqual(alerts(at: 315), [])
        XCTAssertEqual(alerts(at: 330, window: .present), [])
        XCTAssertEqual(alerts(at: 345), [])
        XCTAssertEqual(alerts(at: 644), [])
        XCTAssertEqual(alerts(at: 645), [ios])
    }

    func testWakeAndGap() {
        var monitor = Monitor()
        let absent = sample([device(ios)])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 250, resumed: true), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 549, resumed: false), [])
        XCTAssertEqual(monitor.update(sample([device(ios, .unknown)]), awakeSeconds: 550, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 600, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 899, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 900, resumed: false), [ios])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 1_000, resumed: true), [])
        XCTAssertEqual(monitor.update(sample([device(ios, .unknown)]), awakeSeconds: 1_015, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 1_030, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 1_330, resumed: false), [])
    }

    func testTwoDevices() {
        var monitor = Monitor()
        XCTAssertEqual(monitor.update(sample([device(ios)]), awakeSeconds: 0, resumed: false), [])
        let both = sample([device(ios), device(other)])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 150, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 300, resumed: false), [ios])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 449, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 450, resumed: false), [other])
    }

    func testIncompleteOmissionBreaksPendingButKeepsDeliveredEpisode() {
        var monitor = Monitor()
        let both = sample([device(ios), device(other)])
        XCTAssertEqual(monitor.update(sample([device(ios)]), awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 150, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 300, resumed: false), [ios])
        XCTAssertEqual(monitor.update(sample([], issues: ["Observation unavailable"]), awakeSeconds: 400, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 450, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 749, resumed: false), [])
        XCTAssertEqual(monitor.update(both, awakeSeconds: 750, resumed: false), [other])
    }

    func testUnrelatedIssuesDoNotInvalidateKnownDevices() {
        var monitor = Monitor()
        let known = sample([device(ios)], issues: ["Another device could not be identified"])
        XCTAssertEqual(monitor.update(known, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(known, awakeSeconds: 300, resumed: false), [ios])
        XCTAssertEqual(monitor.update(known, awakeSeconds: 600, resumed: false), [])
    }

    func testReliableExitAllowsNewEpisode() {
        var monitor = Monitor()
        let absent = sample([device(ios)])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 300, resumed: false), [ios])
        XCTAssertEqual(monitor.update(sample([]), awakeSeconds: 315, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 330, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 629, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 630, resumed: false), [ios])
    }

    func testProcessIdentityDoesNotInheritTimerOrDeliveredState() {
        for replacement in [
            DeviceID(udid: ios.udid, pid: 103, startedMicros: 1),
            DeviceID(udid: ios.udid, pid: ios.pid, startedMicros: 2)
        ] {
            var monitor = Monitor()
            XCTAssertEqual(monitor.update(sample([device(ios)]), awakeSeconds: 0, resumed: false), [])
            XCTAssertEqual(monitor.update(sample([device(ios)]), awakeSeconds: 300, resumed: false), [ios])
            let restarted = sample([device(replacement)])
            XCTAssertEqual(monitor.update(restarted, awakeSeconds: 315, resumed: false), [])
            XCTAssertEqual(monitor.update(restarted, awakeSeconds: 614, resumed: false), [])
            XCTAssertEqual(monitor.update(restarted, awakeSeconds: 615, resumed: false), [replacement])
        }
    }

    func testNewMonitorStartsOver() {
        var monitor = Monitor()
        let absent = sample([device(ios)])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 299, resumed: false), [])
        monitor = Monitor()
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 300, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 599, resumed: false), [])
        XCTAssertEqual(monitor.update(absent, awakeSeconds: 600, resumed: false), [ios])
    }
}
