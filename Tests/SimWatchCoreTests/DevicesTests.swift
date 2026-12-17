import Darwin
import Foundation
import XCTest
@testable import SimWatchCore

final class DevicesTests: XCTestCase {
    private let first = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let second = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!

    private func root(
        _ udid: UUID? = nil, pid: Int32 = 101, uid: UInt32 = getuid(),
        name: String? = "Test iPhone", model: String? = "iPhone18,1", version: String? = "27.2",
        environmentID: UUID? = nil, path: String? = nil
    ) -> ProcessInfoRow {
        let id = udid ?? first
        return ProcessInfoRow(
            uid: uid, pid: pid, parentPID: 1, startedMicros: 1_000, name: "launchd_sim",
            bootstrapPath: path ?? "/Volumes/TestData/CoreSimulator/Devices/\(id.uuidString)/data/var/run/launchd_bootstrap.plist",
            simulatorUDID: environmentID, deviceName: name, modelIdentifier: model, runtimeVersion: version
        )
    }

    private func child(
        of parent: Int32 = 101, pid: Int32 = 201, uid: UInt32 = getuid(),
        family: String = "iOS", runtime: String = "27.2", started: UInt64 = 2_000
    ) -> ProcessInfoRow {
        let program = family == "watchOS" ? "Carousel" : "SpringBoard"
        return ProcessInfoRow(
            uid: uid, pid: pid, parentPID: parent, startedMicros: started, name: program,
            executable: "/Volumes/TestRuntime/CoreSimulator/Profiles/Runtimes/\(family) \(runtime).simruntime/Contents/Resources/RuntimeRoot/System/Library/CoreServices/\(program).app/\(program)"
        )
    }

    private func frontend(_ program: String = "Simulator", pid: Int32 = 301, uid: UInt32 = getuid()) -> ProcessInfoRow {
        ProcessInfoRow(
            uid: uid, pid: pid, parentPID: 1, startedMicros: 3_000, name: program,
            executable: "/Applications/TestSDK.app/Contents/Applications/\(program).app/Contents/MacOS/\(program)"
        )
    }

    func testRunningWithoutSimulatorApp() throws {
        let snapshot = Devices.classify(processes: [root(), child()], windows: nil)
        let device = try XCTUnwrap(snapshot.devices.first)
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertEqual(device.id, DeviceID(udid: first, pid: 101, startedMicros: 1_000))
        XCTAssertEqual(device.name, "Test iPhone")
        XCTAssertEqual(device.os, "iOS 27.2")
        XCTAssertEqual(device.window, .absent)
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testSameName() {
        let snapshot = Devices.classify(
            processes: [root(), child(), root(second, pid: 102), child(of: 102, pid: 202)], windows: []
        )
        XCTAssertEqual(Set(snapshot.devices.map(\.id.udid)), [first, second])
        XCTAssertTrue(snapshot.devices.allSatisfy { $0.name == "Test iPhone" && $0.window == .absent })
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testMissingMetadata() throws {
        let partial = Devices.classify(processes: [root(name: nil, version: nil), child()], windows: [])
        let device = try XCTUnwrap(partial.devices.first)
        XCTAssertNil(device.name)
        XCTAssertEqual(device.os, "iOS")
        XCTAssertEqual(device.window, .absent)
        XCTAssertFalse(partial.issues.isEmpty)

        let unidentified = Devices.classify(processes: [root(), child(family: "FutureOS")], windows: [])
        XCTAssertTrue(unidentified.devices.isEmpty)
        XCTAssertFalse(unidentified.issues.isEmpty)
        let unknownModel = Devices.classify(processes: [root(model: "Unknown1,1"), child()], windows: [])
        XCTAssertTrue(unknownModel.devices.isEmpty)
        XCTAssertFalse(unknownModel.issues.isEmpty)
        let missingArguments = ProcessInfoRow(uid: getuid(), pid: 101, parentPID: 1, startedMicros: 1_000, name: "launchd_sim")
        let noIdentity = Devices.classify(processes: [missingArguments, child()], windows: [])
        XCTAssertTrue(noIdentity.devices.isEmpty)
        XCTAssertFalse(noIdentity.issues.isEmpty)
    }

    func testNoSDK() throws {
        let snapshot = Devices.classify(processes: [root(), child(runtime: "99.9")], windows: [])
        let device = try XCTUnwrap(snapshot.devices.first)
        XCTAssertEqual(device.window, .absent)
        XCTAssertEqual(device.os, "iOS 27.2")
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testNonIOS() {
        for family in ["tvOS", "watchOS", "visionOS"] {
            let snapshot = Devices.classify(
                processes: [root(model: "Other1,1"), child(family: family)], windows: []
            )
            XCTAssertTrue(snapshot.devices.isEmpty, family)
            XCTAssertTrue(snapshot.issues.isEmpty, family)
        }
        let physicalTool = ProcessInfoRow(
            uid: getuid(), pid: 401, parentPID: 1, startedMicros: 1_000, name: "SpringBoard",
            executable: "/System/Library/CoreServices/SpringBoard.app/SpringBoard",
            simulatorUDID: first, deviceName: "Test iPhone", modelIdentifier: "iPhone18,1", runtimeVersion: "27.2"
        )
        let physical = Devices.classify(processes: [physicalTool], windows: [])
        XCTAssertTrue(physical.devices.isEmpty)
        XCTAssertTrue(physical.issues.isEmpty)
    }

    func testForeignProcessesAreExcluded() {
        let foreignUID = getuid() == 0 ? UInt32(1) : UInt32(0)
        let snapshot = Devices.classify(processes: [root(uid: foreignUID), child(uid: foreignUID)], windows: [])
        XCTAssertTrue(snapshot.devices.isEmpty)
        XCTAssertTrue(snapshot.issues.isEmpty)
        let own = Devices.classify(processes: [root(), child(), frontend(uid: foreignUID)], windows: [])
        XCTAssertEqual(own.devices.first?.window, .absent)
    }

    func testHelpersAndPathAliasesDoNotDuplicateDevices() {
        let alias = "/Volumes/TestData/CoreSimulator/Devices/\(first.uuidString.lowercased())/data/var/run/launchd_bootstrap.plist"
        let helper = ProcessInfoRow(
            uid: getuid(), pid: 402, parentPID: 101, startedMicros: 2_000, name: "SimulatorService",
            bootstrapPath: alias, simulatorUDID: first, modelIdentifier: "iPhone18,1", runtimeVersion: "27.2"
        )
        let snapshot = Devices.classify(processes: [root(), root(path: alias), child(), helper], windows: [])
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertEqual(snapshot.devices.first?.id.udid, first)
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testDuplicateUDIDDoesNotSelectAnArbitraryProcess() {
        let snapshot = Devices.classify(
            processes: [root(), child(), root(pid: 102), child(of: 102, pid: 202)], windows: []
        )
        XCTAssertTrue(snapshot.devices.isEmpty)
        XCTAssertFalse(snapshot.issues.isEmpty)
    }

    func testLaunchdNameAndDeviceNameDoNotProveIOS() {
        let snapshot = Devices.classify(processes: [root(name: "iPhone iOS 99.9")], windows: [])
        XCTAssertTrue(snapshot.devices.isEmpty)
        XCTAssertFalse(snapshot.issues.isEmpty)
    }

    func testBootstrapIdentityMustBeAnAbsoluteDevicePath() {
        let tail = "CoreSimulator/Devices/\(first.uuidString)/data/var/run/launchd_bootstrap.plist"
        for path in [tail, "/tmp/\(tail).backup", "/tmp/CoreSimulator/Devices/not-a-uuid/data/var/run/launchd_bootstrap.plist", "/tmp/../\(tail)"] {
            let snapshot = Devices.classify(processes: [root(path: path), child()], windows: [])
            XCTAssertTrue(snapshot.devices.isEmpty, path)
            XCTAssertFalse(snapshot.issues.isEmpty, path)
        }
        let mismatch = Devices.classify(processes: [root(environmentID: second), child()], windows: [])
        XCTAssertTrue(mismatch.devices.isEmpty)
        XCTAssertFalse(mismatch.issues.isEmpty)
    }

    func testOSMetadataMustBelongToTheLiveProcessTree() {
        for rows in [
            [root(), child(of: 999)],
            [root(), child(started: 999)],
            [root(), child(uid: getuid() == 0 ? 1 : 0)],
            [root(), child(), child(pid: 202, family: "tvOS")]
        ] {
            let snapshot = Devices.classify(processes: rows, windows: [])
            XCTAssertTrue(snapshot.devices.isEmpty)
            XCTAssertFalse(snapshot.issues.isEmpty)
        }
        let intermediate = ProcessInfoRow(uid: getuid(), pid: 150, parentPID: 101, startedMicros: 1_500, name: "Helper")
        let nested = Devices.classify(processes: [root(), intermediate, child(of: 150)], windows: [])
        XCTAssertEqual(nested.devices.first?.window, .absent)
    }

    func testUnavailableOrAmbiguousWindowsStayUnknown() {
        let rows = [root(), child(), frontend()]
        let alternatives: [[WindowInfoRow]?] = [nil, [], [WindowInfoRow(ownerPID: 301, layer: 0)]]
        for windows in alternatives {
            let snapshot = Devices.classify(processes: rows, windows: windows)
            XCTAssertEqual(snapshot.devices.first?.window, .unknown)
        }
        let unavailableFrontend = ProcessInfoRow(uid: getuid(), pid: 301, parentPID: 1, startedMicros: 3_000, name: "Simulator")
        let unavailable = Devices.classify(processes: [root(), child(), unavailableFrontend], windows: [])
        XCTAssertEqual(unavailable.devices.first?.window, .unknown)
    }

    func testUnreadableFrontendDoesNotAdvanceOrDeliverReminder() {
        let rows = [root(), child()]
        let complete = Devices.classify(processes: rows, windows: [])
        // Процесс интерфейса выпал из списка при отказе чтения его BSD-метаданных.
        let incomplete = Devices.classify(processes: rows, windows: [], processListComplete: false)
        let id = DeviceID(udid: first, pid: 101, startedMicros: 1_000)
        XCTAssertEqual(incomplete.devices.map(\.id), [id])
        XCTAssertEqual(incomplete.devices.first?.window, .unknown)
        XCTAssertFalse(incomplete.issues.isEmpty)

        for initial in [complete, incomplete] {
            var monitor = Monitor()
            XCTAssertEqual(monitor.update(initial, awakeSeconds: 0, resumed: false), [])
            for time in [299.0, 300.0, 900.0] {
                XCTAssertEqual(monitor.update(incomplete, awakeSeconds: time, resumed: false), [])
            }
            XCTAssertEqual(monitor.update(complete, awakeSeconds: 915, resumed: false), [])
            XCTAssertEqual(monitor.update(complete, awakeSeconds: 1_214, resumed: false), [])
            XCTAssertEqual(monitor.update(complete, awakeSeconds: 1_215, resumed: false), [id])
        }
    }

    func testIncompleteProcessListKeepsConfirmedWindowEvidence() {
        let snapshot = Devices.classify(
            processes: [root(), child(), frontend()],
            windows: [WindowInfoRow(ownerPID: 301, layer: 0, title: "Test iPhone — iOS 27.2", isOnScreen: false)],
            processListComplete: false
        )
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertEqual(snapshot.devices.first?.os, "iOS 27.2")
        XCTAssertEqual(snapshot.devices.first?.window, .present)
        XCTAssertFalse(snapshot.issues.isEmpty)
    }

    func testUnrelatedDeviceIssueKeepsConfirmedHeadlessEvidence() {
        let snapshot = Devices.classify(processes: [root(), child(), root(second, pid: 102)], windows: [])
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertEqual(snapshot.devices.first?.window, .absent)
        XCTAssertFalse(snapshot.issues.isEmpty)
        var monitor = Monitor()
        XCTAssertEqual(monitor.update(snapshot, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(
            monitor.update(snapshot, awakeSeconds: 300, resumed: false),
            [DeviceID(udid: first, pid: 101, startedMicros: 1_000)]
        )
    }

    func testConfirmedMinimizedHiddenOrOtherSpaceWindowIsPresent() {
        let snapshot = Devices.classify(
            processes: [root(), child(), frontend()],
            windows: [WindowInfoRow(ownerPID: 301, layer: 0, title: "Test iPhone — iOS 27.2", isOnScreen: false)]
        )
        XCTAssertEqual(snapshot.devices.first?.window, .present)
        XCTAssertTrue(snapshot.issues.isEmpty)
    }

    func testDeviceHubFrontendAliasesAreConservative() {
        for program in ["DeviceHub", "Device Hub"] {
            let rows = [root(), child(), frontend(program)]
            XCTAssertEqual(Devices.classify(processes: rows, windows: []).devices.first?.window, .unknown)
            let titled = [WindowInfoRow(ownerPID: 301, layer: 0, title: "Test iPhone — iOS 27.2", isOnScreen: false)]
            XCTAssertEqual(Devices.classify(processes: rows, windows: titled).devices.first?.window, .present)
        }
    }

    func testSameNameWindowCannotConfirmEitherDevice() {
        let snapshot = Devices.classify(
            processes: [root(), child(), root(second, pid: 102), child(of: 102, pid: 202), frontend()],
            windows: [WindowInfoRow(ownerPID: 301, layer: 0, title: "Test iPhone")]
        )
        XCTAssertEqual(snapshot.devices.count, 2)
        XCTAssertTrue(snapshot.devices.allSatisfy { $0.window == .unknown })
    }

    func testUnrelatedWindowsAndHelpersCannotConfirmADevice() {
        let rows = [root(), child(), frontend()]
        for window in [
            WindowInfoRow(ownerPID: 999, layer: 0, title: "Test iPhone"),
            WindowInfoRow(ownerPID: 301, layer: 1, title: "Test iPhone"),
            WindowInfoRow(ownerPID: 301, title: "Test iPhone"),
            WindowInfoRow(ownerPID: 301, layer: 0, title: "Settings")
        ] {
            XCTAssertEqual(Devices.classify(processes: rows, windows: [window]).devices.first?.window, .unknown)
        }
        let collision = Devices.classify(
            processes: [root(name: "Settings"), child(), frontend()],
            windows: [WindowInfoRow(ownerPID: 301, layer: 0, title: "Settings")]
        )
        XCTAssertEqual(collision.devices.first?.window, .unknown)
        var monitor = Monitor()
        let headless = Devices.classify(processes: [root(name: "Settings"), child()], windows: [])
        let id = DeviceID(udid: first, pid: 101, startedMicros: 1_000)
        XCTAssertEqual(monitor.update(headless, awakeSeconds: 0, resumed: false), [])
        XCTAssertEqual(monitor.update(headless, awakeSeconds: 300, resumed: false), [id])
        monitor.acknowledgeDelivery([id])
        XCTAssertEqual(monitor.update(collision, awakeSeconds: 315, resumed: false), [])
        XCTAssertEqual(monitor.update(headless, awakeSeconds: 330, resumed: false), [])
        XCTAssertEqual(monitor.update(headless, awakeSeconds: 630, resumed: false), [])

        let helper = ProcessInfoRow(
            uid: getuid(), pid: 301, parentPID: 1, startedMicros: 3_000, name: "Simulator",
            executable: "/Applications/TestSDK.app/Contents/XPCServices/Simulator"
        )
        XCTAssertEqual(Devices.classify(processes: [root(), child(), helper], windows: []).devices.first?.window, .absent)
    }

    func testRuntimeVersionComesOnlyFromValidatedMetadata() throws {
        for version in ["iOS 27.2", "27..2", "27.2 preview", ""] {
            let snapshot = Devices.classify(processes: [root(version: version), child()], windows: [])
            XCTAssertEqual(try XCTUnwrap(snapshot.devices.first).os, "iOS")
            XCTAssertFalse(snapshot.issues.isEmpty)
        }
    }

    private func arguments(_ environment: [String], bootstrap: String? = nil) -> [UInt8] {
        let path = bootstrap ?? "/Volumes/TestData/CoreSimulator/Devices/\(first.uuidString)/data/var/run/launchd_bootstrap.plist"
        var argc: Int32 = 3
        var bytes = withUnsafeBytes(of: &argc) { Array($0) }
        bytes += Array("/usr/libexec/launchd_sim\0\0\0launchd_sim\0\(path)\0--unused\0".utf8)
        for value in environment { bytes += Array(value.utf8) + [0] }
        return bytes + [0]
    }

    func testKernelArgumentsKeepOnlyRequiredSimulatorMetadata() throws {
        let metadata = try XCTUnwrap(LaunchMetadata.parse(arguments([
            "UNRELATED=not-retained", "SIMULATOR_UDID=\(first.uuidString)", "SIMULATOR_DEVICE_NAME=Test iPhone",
            "SIMULATOR_MODEL_IDENTIFIER=iPhone18,1", "SIMULATOR_RUNTIME_VERSION=27.2"
        ])))
        XCTAssertEqual(metadata.bootstrapPath, "/Volumes/TestData/CoreSimulator/Devices/\(first.uuidString)/data/var/run/launchd_bootstrap.plist")
        XCTAssertEqual(metadata.simulatorUDID, first)
        XCTAssertEqual(metadata.deviceName, "Test iPhone")
        XCTAssertEqual(metadata.modelIdentifier, "iPhone18,1")
        XCTAssertEqual(metadata.runtimeVersion, "27.2")
    }

    func testMalformedOrConflictingKernelArgumentsAreIncomplete() {
        XCTAssertNil(LaunchMetadata.parse([]))
        XCTAssertNil(LaunchMetadata.parse([255, 255, 255, 255, 0]))
        let truncated = Array(arguments(["SIMULATOR_DEVICE_NAME=Test iPhone"]).dropLast(2))
        XCTAssertNil(LaunchMetadata.parse(truncated))
        XCTAssertNil(LaunchMetadata.parse(arguments(["SIMULATOR_UDID=invalid"])))
        XCTAssertNil(LaunchMetadata.parse(arguments(["SIMULATOR_DEVICE_NAME=First", "SIMULATOR_DEVICE_NAME=Second"])))
    }

    @MainActor
    func testCaptureIsSerializedOffMainThread() async {
        let probe = CaptureProbe()
        let expected = Device(id: DeviceID(udid: first, pid: 101, startedMicros: 1_000), name: "Test iPhone", os: "iOS 27.2", window: .absent)
        let observation = Observation(sample: { probe.sample(expected) })
        let samples = await withTaskGroup(of: Snapshot.self, returning: [Snapshot].self) { group in
            for _ in 0..<8 { group.addTask { await observation.capture() } }
            var result: [Snapshot] = []
            for await snapshot in group { result.append(snapshot) }
            return result
        }
        XCTAssertEqual(samples.count, 8)
        XCTAssertTrue(samples.allSatisfy { $0.devices.first?.id == expected.id })
        let result = probe.result()
        XCTAssertEqual(result.calls, 8)
        XCTAssertEqual(result.maximumConcurrent, 1)
        XCTAssertFalse(result.usedMainThread)
    }
}

private final class CaptureProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private var maximum = 0
    private var calls = 0
    private var mainThread = false

    func sample(_ device: Device) -> Snapshot {
        lock.lock()
        active += 1
        calls += 1
        maximum = max(maximum, active)
        mainThread = mainThread || Thread.isMainThread
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.005)
        lock.lock()
        active -= 1
        lock.unlock()
        return Snapshot(devices: [device], issues: [])
    }

    func result() -> (calls: Int, maximumConcurrent: Int, usedMainThread: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (calls, maximum, mainThread)
    }
}
