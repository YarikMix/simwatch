import Darwin
import Foundation

public struct ProcessInfoRow: Sendable {
    public let uid: UInt32
    public let pid: Int32
    public let parentPID: Int32
    public let startedMicros: UInt64
    public let name: String
    public let executable: String?
    public let bootstrapPath: String?
    public let simulatorUDID: UUID?
    public let deviceName: String?
    public let modelIdentifier: String?
    public let runtimeVersion: String?

    public init(
        uid: UInt32, pid: Int32, parentPID: Int32, startedMicros: UInt64, name: String,
        executable: String? = nil, bootstrapPath: String? = nil, simulatorUDID: UUID? = nil,
        deviceName: String? = nil, modelIdentifier: String? = nil, runtimeVersion: String? = nil
    ) {
        self.uid = uid
        self.pid = pid
        self.parentPID = parentPID
        self.startedMicros = startedMicros
        self.name = name
        self.executable = executable
        self.bootstrapPath = bootstrapPath
        self.simulatorUDID = simulatorUDID
        self.deviceName = deviceName
        self.modelIdentifier = modelIdentifier
        self.runtimeVersion = runtimeVersion
    }
}

public struct WindowInfoRow: Sendable {
    public let ownerPID: Int32
    public let layer: Int?
    public let title: String?
    public let isOnScreen: Bool?

    public init(ownerPID: Int32, layer: Int? = nil, title: String? = nil, isOnScreen: Bool? = nil) {
        self.ownerPID = ownerPID
        self.layer = layer
        self.title = title
        self.isOnScreen = isOnScreen
    }
}

public enum Devices {
    public static func classify(processes: [ProcessInfoRow], windows: [WindowInfoRow]?) -> Snapshot {
        Snapshot(devices: [], issues: [])
    }
}
