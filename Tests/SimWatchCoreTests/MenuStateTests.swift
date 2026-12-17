import Foundation
import XCTest
import SimWatchCore

final class MenuStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private let id = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, pid: 101, startedMicros: 400_000_000)

    private func device(_ window: WindowState) -> Device {
        Device(id: id, name: "Test iPhone", os: "iOS", window: window)
    }

    func testEmpty() {
        let empty = MenuState(snapshot: Snapshot(devices: [], issues: []), now: now)
        XCTAssertFalse(empty.visible)
        XCTAssertEqual(empty.count, 0)
        XCTAssertFalse(empty.warning)
        XCTAssertFalse(empty.incomplete)
    }

    func testFailure() {
        let incomplete = MenuState(snapshot: Snapshot(devices: [], issues: ["observation.processListUnavailable"]), now: now)
        XCTAssertTrue(incomplete.visible)
        XCTAssertTrue(incomplete.incomplete)
        XCTAssertEqual(incomplete.count, 0)
        XCTAssertFalse(incomplete.warning)
    }

    func testKnownDevicesSurvivePartialObservation() {
        let known = device(.absent)
        let state = MenuState(snapshot: Snapshot(devices: [known], issues: ["observation.deviceTypeUnavailable"]), now: now)
        XCTAssertEqual(state.devices.map(\.id), [id])
        XCTAssertEqual(state.count, 1)
        XCTAssertTrue(state.visible)
        XCTAssertTrue(state.incomplete)
        XCTAssertTrue(state.warning)
        XCTAssertEqual(state.uptime(for: known), 600)
    }

    func testUnknownWindowDoesNotWarnOrInventUptime() {
        let unknown = Device(id: DeviceID(udid: id.udid, pid: 102, startedMicros: 1_001_000_000), name: nil, os: nil, window: .unknown)
        let state = MenuState(snapshot: Snapshot(devices: [unknown], issues: []), now: now)
        XCTAssertTrue(state.visible)
        XCTAssertFalse(state.warning)
        XCTAssertNil(state.uptime(for: unknown))
        XCTAssertFalse(MenuState(snapshot: Snapshot(devices: [device(.present)], issues: []), now: now).warning)
    }

    func testDenied() {
        var session = MenuSession(notificationsEnabled: true)
        session.authorization = .denied
        XCTAssertFalse(session.canNotify)
        let state = MenuState(snapshot: Snapshot(devices: [device(.absent)], issues: []), now: now)
        XCTAssertTrue(state.visible)
        XCTAssertTrue(state.warning)
        session.authorization = .authorized
        XCTAssertTrue(session.canNotify)
        session.notificationsEnabled = false
        XCTAssertFalse(session.canNotify)
    }

    func testReopen() {
        var session = MenuSession(notificationsEnabled: false)
        session.launch(isFirstLaunch: true, isLoginLaunch: true)
        XCTAssertFalse(session.settingsVisible)
        XCTAssertFalse(MenuState(snapshot: Snapshot(devices: [], issues: []), now: now).visible)
        session.reopen()
        XCTAssertTrue(session.settingsVisible)
    }

    func testFirstLaunchIsDiscoverableButOrdinaryLaunchIsQuiet() {
        var first = MenuSession(notificationsEnabled: false)
        first.launch(isFirstLaunch: true, isLoginLaunch: false)
        XCTAssertTrue(first.settingsVisible)
        var later = MenuSession(notificationsEnabled: false)
        later.launch(isFirstLaunch: false, isLoginLaunch: false)
        XCTAssertFalse(later.settingsVisible)
        XCTAssertFalse(later.canNotify)
    }
}
