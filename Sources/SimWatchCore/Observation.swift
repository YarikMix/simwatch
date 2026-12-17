import Foundation

struct LaunchMetadata: Sendable {
    let bootstrapPath: String?
    let simulatorUDID: UUID?
    let deviceName: String?
    let modelIdentifier: String?
    let runtimeVersion: String?

    static func parse(_ bytes: [UInt8]) -> LaunchMetadata? {
        nil
    }
}

public actor Observation {
    private let sample: @Sendable () -> Snapshot

    public init() {
        sample = { Snapshot(devices: [], issues: []) }
    }

    init(sample: @escaping @Sendable () -> Snapshot) {
        self.sample = sample
    }

    public func capture() async -> Snapshot {
        Snapshot(devices: [], issues: [])
    }
}
