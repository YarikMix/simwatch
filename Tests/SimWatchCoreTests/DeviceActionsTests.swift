import Foundation
import XCTest
@testable import SimWatchCore

@MainActor
final class DeviceActionsTests: XCTestCase {
    private let selected = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, pid: 101, startedMicros: 1_000)
    private let other = DeviceID(udid: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, pid: 102, startedMicros: 2_000)

    private func sample(_ ids: [DeviceID], window: WindowState = .absent, issues: [String] = []) -> Snapshot {
        Snapshot(devices: ids.map { Device(id: $0, name: "Test iPhone", os: "iOS 27.2", window: window) }, issues: issues)
    }

    private func expect(_ expected: DeviceActionError, operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Операция должна завершиться ошибкой")
        } catch {
            XCTAssertEqual(error as? DeviceActionError, expected)
        }
    }

    func testPIDReuse() async {
        let replacement = DeviceID(udid: other.udid, pid: selected.pid, startedMicros: 3_000)
        let fixture = ActionFixture(snapshots: [sample([replacement])], ids: [selected])
        let actions = await fixture.actions()
        await expect(.staleDevice) { try await actions.shutdown(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testSameUDIDAfterReboot() async {
        let replacement = DeviceID(udid: selected.udid, pid: selected.pid, startedMicros: 3_000)
        let fixture = ActionFixture(snapshots: [sample([replacement])], ids: [selected])
        let actions = await fixture.actions()
        await expect(.staleDevice) { try await actions.shutdown(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testAmbiguousUDID() async {
        let duplicate = DeviceID(udid: selected.udid, pid: other.pid, startedMicros: 3_000)
        let fixture = ActionFixture(snapshots: [sample([selected, duplicate])], ids: [selected])
        let actions = await fixture.actions()
        await expect(.ambiguousDevice) { try await actions.shutdown(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testCancellation() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected], sdkDelay: .seconds(10))
        let actions = await fixture.actions()
        let task = Task { try await actions.shutdown(selected) }
        task.cancel()
        do {
            try await task.value
            XCTFail("Отмена не должна выполнять команду")
        } catch { XCTAssertTrue(error is CancellationError) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testMissingSDK() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected], sdkAvailable: false)
        let actions = await fixture.actions()
        await expect(.missingSDK) { try await actions.shutdown(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testTimeout() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected], sdkDelay: .seconds(10))
        let actions = await fixture.actions(timeout: .milliseconds(30))
        await expect(.timedOut) { try await actions.shutdown(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testOnlySelectedDevice() async throws {
        let fixture = ActionFixture(
            snapshots: [sample([selected, other]), sample([selected, other]), sample([other])], ids: [selected, other]
        )
        let actions = await fixture.actions()
        do { try await actions.shutdown(selected) }
        catch { XCTFail("Адресное выключение должно подтвердиться: \(error)") }
        let commands = await fixture.commands
        let targets = commands.filter { $0.arguments.contains("shutdown") }.compactMap { $0.arguments.last.flatMap(UUID.init(uuidString:)) }
        XCTAssertEqual(targets, [selected.udid])
        let command = try XCTUnwrap(commands.first { $0.arguments.contains("shutdown") })
        XCTAssertEqual(command.arguments, ["--set", "default", "shutdown", selected.udid.uuidString])
        XCTAssertEqual(command.executable.path, "/Applications/TestXcode.app/Contents/Developer/usr/bin/simctl")
        XCTAssertEqual(command.environment["DEVELOPER_DIR"], "/Applications/TestXcode.app/Contents/Developer")
        XCTAssertNil(command.environment["SIMULATOR_DEVICE_SET_PATH"])
    }

    func testRevalidatesAfterToolLookup() async {
        let replacement = DeviceID(udid: selected.udid, pid: other.pid, startedMicros: 3_000)
        let fixture = ActionFixture(snapshots: [sample([selected]), sample([replacement])], ids: [selected])
        let actions = await fixture.actions()
        await expect(.staleDevice) { try await actions.shutdown(selected) }
        let sent = await fixture.commands.filter { $0.arguments.contains("shutdown") }
        XCTAssertTrue(sent.isEmpty)
    }

    func testOnlyBootedIOSDeviceInDefaultSetCanBeTargeted() async {
        for (runtime, state, ids) in [
            ("com.apple.CoreSimulator.SimRuntime.tvOS-27-2", "Booted", [selected]),
            ("com.apple.CoreSimulator.SimRuntime.iOS-27-2", "Shutdown", [selected]),
            ("com.apple.CoreSimulator.SimRuntime.iOS-27-2", "Booted", [other])
        ] {
            let fixture = ActionFixture(snapshots: [sample([selected])], ids: ids, runtime: runtime, state: state)
            let actions = await fixture.actions()
            await expect(.notInDefaultSet) { try await actions.shutdown(selected) }
            let sent = await fixture.commands.filter { $0.arguments.contains("shutdown") }
            XCTAssertTrue(sent.isEmpty)
        }
    }

    func testAmbiguousToolTargetDoesNotShutdown() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected, selected])
        let actions = await fixture.actions()
        await expect(.ambiguousDevice) { try await actions.shutdown(selected) }
        let sent = await fixture.commands.filter { $0.arguments.contains("shutdown") }
        XCTAssertTrue(sent.isEmpty)
    }

    func testRemainingProcessIsNotSuccess() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected])
        let actions = await fixture.actions(timeout: .milliseconds(80))
        await expect(.timedOut) { try await actions.shutdown(selected) }
        let sent = await fixture.commands.filter { $0.arguments.contains("shutdown") }
        XCTAssertEqual(sent.count, 1)
    }

    func testIncompleteSnapshotCannotConfirmDisappearance() async {
        let fixture = ActionFixture(
            snapshots: [sample([selected]), sample([selected]), sample([], issues: ["observation.processListUnavailable"])], ids: [selected]
        )
        let actions = await fixture.actions()
        await expect(.observationIncomplete) { try await actions.shutdown(selected) }
    }

    func testRebootDuringConfirmationIsNotShutdownSuccess() async {
        let replacement = DeviceID(udid: selected.udid, pid: other.pid, startedMicros: 3_000)
        let fixture = ActionFixture(snapshots: [sample([selected]), sample([selected]), sample([replacement])], ids: [selected])
        let actions = await fixture.actions()
        await expect(.staleDevice) { try await actions.shutdown(selected) }
    }

    func testShowOpensOnlySelectedRunningDevice() async {
        let fixture = ActionFixture(
            snapshots: [sample([selected]), sample([selected]), sample([selected], window: .present)], ids: [selected]
        )
        let actions = await fixture.actions()
        do { try await actions.show(selected) }
        catch { XCTFail("Должно открыться окно выбранного работающего устройства: \(error)") }
        let commands = await fixture.commands
        let openings = commands.filter { $0.executable.path == "/usr/bin/open" }
        XCTAssertEqual(openings.count, 1)
        XCTAssertEqual(openings.first?.arguments, ["-a", "/Applications/TestXcode.app/Contents/Developer/Applications/Simulator.app", "--args", "-CurrentDeviceUDID", selected.udid.uuidString])
        XCTAssertFalse(commands.contains { $0.arguments.contains("boot") || $0.arguments.contains("shutdown") })
    }

    func testUnknownWindowDoesNotOpenAnotherInterface() async {
        let fixture = ActionFixture(snapshots: [sample([selected], window: .unknown)], ids: [selected])
        let actions = await fixture.actions()
        await expect(.windowUnknown) { try await actions.show(selected) }
        let sent = await fixture.commands
        XCTAssertTrue(sent.isEmpty)
    }

    func testCommandFailureIsReported() async {
        let fixture = ActionFixture(snapshots: [sample([selected])], ids: [selected], commandFails: true)
        let actions = await fixture.actions()
        await expect(.commandFailed) { try await actions.shutdown(selected) }
        let sent = await fixture.commands.filter { $0.arguments.contains("shutdown") }
        XCTAssertTrue(sent.isEmpty)
    }
}

private actor ActionFixture {
    var snapshots: [Snapshot]
    var commands: [ActionCommand] = []
    let ids: [DeviceID]
    let sdkAvailable: Bool
    let sdkDelay: Duration
    let runtime: String
    let state: String
    let commandFails: Bool

    init(
        snapshots: [Snapshot], ids: [DeviceID], sdkAvailable: Bool = true, sdkDelay: Duration = .zero,
        runtime: String = "com.apple.CoreSimulator.SimRuntime.iOS-27-2", state: String = "Booted", commandFails: Bool = false
    ) {
        self.snapshots = snapshots
        self.ids = ids
        self.sdkAvailable = sdkAvailable
        self.sdkDelay = sdkDelay
        self.runtime = runtime
        self.state = state
        self.commandFails = commandFails
    }

    func actions(timeout: Duration = .seconds(1)) -> DeviceActions {
        DeviceActions(capture: { await self.capture() }, locateTools: { try await self.tools() }, run: { try await self.execute($0) }, timeout: timeout)
    }

    func capture() -> Snapshot {
        if snapshots.count > 1 { return snapshots.removeFirst() }
        return snapshots[0]
    }

    func tools() async throws -> ActionTools {
        try await Task.sleep(for: sdkDelay)
        guard sdkAvailable else { throw DeviceActionError.missingSDK }
        return ActionTools(developerDirectory: URL(fileURLWithPath: "/Applications/TestXcode.app/Contents/Developer"))
    }

    func execute(_ command: ActionCommand) throws -> Data {
        commands.append(command)
        if commandFails { throw DeviceActionError.commandFailed }
        let devices = ids.map { ["udid": $0.udid.uuidString, "state": state, "isAvailable": true] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: ["devices": [runtime: devices]])
    }
}
