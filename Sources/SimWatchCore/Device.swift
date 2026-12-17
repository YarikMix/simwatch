import Foundation

public struct DeviceID: Hashable, Sendable {
    public let udid: UUID
    public let pid: Int32
    public let startedMicros: UInt64

    public init(udid: UUID, pid: Int32, startedMicros: UInt64) {
        self.udid = udid
        self.pid = pid
        self.startedMicros = startedMicros
    }
}

public enum WindowState: Sendable {
    case present, absent, unknown
}

public struct Device: Sendable {
    public let id: DeviceID
    public let name: String?
    public let os: String?
    public let window: WindowState

    public init(id: DeviceID, name: String?, os: String?, window: WindowState) {
        self.id = id
        self.name = name
        self.os = os
        self.window = window
    }
}

public struct Snapshot: Sendable {
    public let devices: [Device]
    public let issues: [String]

    public init(devices: [Device], issues: [String]) {
        self.devices = devices
        self.issues = issues
    }
}
