public struct Monitor: Sendable {
    private enum Episode: Sendable, Equatable {
        case pending(since: Double)
        case due
        case delivered
    }

    private var episodes: [DeviceID: Episode] = [:]

    public init() {}

    public mutating func acknowledgeDelivery(_ ids: [DeviceID]) {
        for id in ids {
            if episodes[id] == .due { episodes[id] = .delivered }
        }
    }

    public mutating func update(_ sample: Snapshot, awakeSeconds: Double, resumed: Bool) -> [DeviceID] {
        let observed = Set(sample.devices.lazy.map(\.id))
        for (id, episode) in episodes {
            if !observed.contains(id) {
                // Неполная выборка прерывает отсчёт, но не разрешает повторное уведомление.
                if sample.issues.isEmpty || episode != .delivered {
                    episodes.removeValue(forKey: id)
                }
            } else if resumed, episode != .delivered {
                episodes.removeValue(forKey: id)
            }
        }

        var alerts: [DeviceID] = []
        for device in sample.devices {
            switch device.window {
            case .present:
                episodes.removeValue(forKey: device.id)
            case .unknown:
                if episodes[device.id] != .delivered {
                    episodes.removeValue(forKey: device.id)
                }
            case .absent:
                switch episodes[device.id] {
                case nil:
                    episodes[device.id] = .pending(since: awakeSeconds)
                case .pending(let since):
                    if awakeSeconds - since >= 300 {
                        episodes[device.id] = .due
                        alerts.append(device.id)
                    }
                case .due:
                    alerts.append(device.id)
                case .delivered:
                    break
                }
            }
        }
        return alerts
    }
}
