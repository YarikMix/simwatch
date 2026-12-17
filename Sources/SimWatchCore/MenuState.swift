import Foundation

public struct MenuState: Sendable {
    public let count: Int
    public let visible: Bool
    public let warning: Bool
    public let incomplete: Bool
    public let devices: [Device]
    private let now: Date

    public init(snapshot: Snapshot, now: Date) {
        devices = snapshot.devices
        count = devices.count
        incomplete = !snapshot.issues.isEmpty
        visible = count > 0 || incomplete
        warning = devices.contains { $0.window == .absent }
        self.now = now
    }

    public func uptime(for device: Device) -> TimeInterval? {
        let elapsed = now.timeIntervalSince1970 - Double(device.id.startedMicros) / 1_000_000
        return elapsed >= 0 ? elapsed : nil
    }
}

public enum NotificationAuthorization: Sendable {
    case notDetermined, denied, authorized
}

public struct MenuSession: Sendable {
    public var notificationsEnabled: Bool
    public var authorization: NotificationAuthorization = .notDetermined
    public var settingsVisible = false
    public var canNotify: Bool { notificationsEnabled && authorization == .authorized }

    public init(notificationsEnabled: Bool) {
        self.notificationsEnabled = notificationsEnabled
    }

    public mutating func launch(isFirstLaunch: Bool, isLoginLaunch: Bool) {
        settingsVisible = isFirstLaunch && !isLoginLaunch
    }

    public mutating func reopen() {
        settingsVisible = true
    }
}
