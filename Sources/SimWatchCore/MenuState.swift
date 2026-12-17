import Foundation

public struct MenuState: Sendable {
    public let count = 0
    public let visible = false
    public let warning = false
    public let incomplete = false
    public let devices: [Device] = []

    public init(snapshot: Snapshot, now: Date) {}
    public func uptime(for device: Device) -> TimeInterval? { nil }
}

public enum NotificationAuthorization: Sendable {
    case notDetermined, denied, authorized
}

public struct MenuSession: Sendable {
    public var notificationsEnabled: Bool
    public var authorization: NotificationAuthorization = .notDetermined
    public var settingsVisible = false
    public var canNotify: Bool { true }

    public init(notificationsEnabled: Bool) {
        self.notificationsEnabled = notificationsEnabled
    }

    public mutating func launch(isFirstLaunch: Bool, isLoginLaunch: Bool) {}
    public mutating func reopen() {}
}
