import Foundation

public enum DeviceActionError: String, Error {
    case staleDevice = "actions.error.stale"
    case ambiguousDevice = "actions.error.ambiguous"
    case observationIncomplete = "actions.error.observation"
    case missingSDK = "actions.error.sdk"
    case notInDefaultSet = "actions.error.target"
    case commandFailed = "actions.error.command"
    case timedOut = "actions.error.timeout"
    case windowUnknown = "actions.error.window"
}

struct ActionTools: Sendable {
    let developerDirectory: URL
    var simctl: URL { developerDirectory.appendingPathComponent("usr/bin/simctl") }
    var simulator: URL { developerDirectory.appendingPathComponent("Applications/Simulator.app") }
}

struct ActionCommand: Sendable {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
}

public struct DeviceActions: Sendable {
    let capture: @Sendable () async -> Snapshot
    let locateTools: @Sendable () async throws -> ActionTools
    let run: @Sendable (ActionCommand) async throws -> Data
    let timeout: Duration

    init(
        capture: @escaping @Sendable () async -> Snapshot,
        locateTools: @escaping @Sendable () async throws -> ActionTools,
        run: @escaping @Sendable (ActionCommand) async throws -> Data,
        timeout: Duration = .seconds(30)
    ) {
        self.capture = capture
        self.locateTools = locateTools
        self.run = run
        self.timeout = timeout
    }

    public func show(_ id: DeviceID) async throws { throw DeviceActionError.missingSDK }
    public func shutdown(_ id: DeviceID) async throws { throw DeviceActionError.missingSDK }
}
