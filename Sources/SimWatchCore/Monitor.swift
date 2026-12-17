public struct Monitor: Sendable {
    public init() {}

    public mutating func update(_ sample: Snapshot, awakeSeconds: Double, resumed: Bool) -> [DeviceID] {
        return []
    }
}
