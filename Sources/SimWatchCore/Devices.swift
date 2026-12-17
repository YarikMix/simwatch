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
    static let frontendNames: Set<String> = ["Simulator", "DeviceHub", "Device Hub"]
    static let runtimePrograms: Set<String> = ["SpringBoard", "Carousel"]

    public static func classify(
        processes: [ProcessInfoRow], windows: [WindowInfoRow]?, processListComplete: Bool = true
    ) -> Snapshot {
        var issues: Set<String> = []
        if !processListComplete { issues.insert("observation.processListIncomplete") }
        var byPID: [Int32: ProcessInfoRow] = [:]
        var conflictingPIDs: Set<Int32> = []
        let uid = getuid()
        for row in processes where row.uid == uid {
            guard row.pid > 0, row.startedMicros > 0 else {
                issues.insert("observation.processIdentityUnavailable")
                continue
            }
            if let previous = byPID[row.pid], !equivalent(previous, row) {
                conflictingPIDs.insert(row.pid)
                issues.insert("observation.processIdentityAmbiguous")
            } else {
                byPID[row.pid] = row
            }
        }
        for pid in conflictingPIDs { byPID.removeValue(forKey: pid) }

        var launches: [UUID: ProcessInfoRow] = [:]
        var ambiguousUDIDs: Set<UUID> = []
        for row in byPID.values where row.name == "launchd_sim" {
            guard let udid = bootstrapUDID(row.bootstrapPath),
                  row.simulatorUDID == nil || row.simulatorUDID == udid else {
                issues.insert("observation.deviceIdentityUnavailable")
                continue
            }
            if launches[udid] != nil {
                ambiguousUDIDs.insert(udid)
                issues.insert("observation.deviceIdentityAmbiguous")
            } else {
                launches[udid] = row
            }
        }

        var families: [Int32: Set<String>] = [:]
        for row in byPID.values where runtimePrograms.contains(row.name) {
            if let ancestor = launchAncestor(of: row, in: byPID),
               let family = runtimeFamily(row) {
                families[ancestor, default: []].insert(family)
            }
        }

        let frontends = byPID.values.filter(isFrontend)
        var devices: [Device] = []
        for (udid, launch) in launches where !ambiguousUDIDs.contains(udid) {
            guard let family = families[launch.pid], family.count == 1 else {
                issues.insert("observation.operatingSystemUnavailable")
                continue
            }
            guard family.contains("iOS") else { continue }
            guard let model = launch.modelIdentifier, isIOSModel(model) else {
                issues.insert("observation.deviceTypeUnavailable")
                continue
            }
            let name = launch.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let deviceName = name?.isEmpty == false ? name : nil
            let version = launch.runtimeVersion.flatMap { isVersion($0) ? $0 : nil }
            if deviceName == nil || version == nil {
                issues.insert("observation.deviceMetadataUnavailable")
            }
            devices.append(Device(
                id: DeviceID(udid: udid, pid: launch.pid, startedMicros: launch.startedMicros),
                name: deviceName, os: version.map { "iOS \($0)" } ?? "iOS",
                window: frontends.isEmpty && processListComplete ? .absent : .unknown
            ))
        }
        devices.sort { $0.id.pid < $1.id.pid }

        if !frontends.isEmpty, !devices.isEmpty {
            if let windows {
                let owners = Set(frontends.lazy.filter { $0.executable != nil }.map(\.pid))
                var confirmed: Set<DeviceID> = []
                for window in windows where owners.contains(window.ownerPID) && window.layer == 0 {
                    guard let title = window.title else { continue }
                    var matches = devices.lazy.filter { titleMatches(title, device: $0) }.makeIterator()
                    if let match = matches.next(), matches.next() == nil { confirmed.insert(match.id) }
                }
                if !confirmed.isEmpty {
                    devices = devices.map {
                        Device(id: $0.id, name: $0.name, os: $0.os, window: confirmed.contains($0.id) ? .present : .unknown)
                    }
                }
            } else {
                issues.insert("observation.windowsUnavailable")
            }
        }
        return Snapshot(devices: devices, issues: issues.sorted())
    }

    static func isFrontend(_ row: ProcessInfoRow) -> Bool {
        guard frontendNames.contains(row.name) else { return false }
        // Неудача чтения метаданных интерфейса не доказывает отсутствие его окон.
        guard let executable = row.executable else { return true }
        return frontendNames.contains { app in
            frontendNames.contains { binary in
                executable.hasSuffix("/\(app).app/Contents/MacOS/\(binary)")
            }
        }
    }

    static func launchAncestor(of row: ProcessInfoRow, in processes: [Int32: ProcessInfoRow]) -> Int32? {
        var child = row
        var visited: Set<Int32> = [row.pid]
        while let parent = processes[child.parentPID],
              visited.insert(parent.pid).inserted,
              parent.startedMicros <= child.startedMicros {
            if parent.name == "launchd_sim" { return parent.pid }
            child = parent
        }
        return nil
    }

    private static func equivalent(_ lhs: ProcessInfoRow, _ rhs: ProcessInfoRow) -> Bool {
        guard lhs.startedMicros == rhs.startedMicros, lhs.parentPID == rhs.parentPID, lhs.name == rhs.name,
              lhs.executable == rhs.executable, lhs.simulatorUDID == rhs.simulatorUDID,
              lhs.deviceName == rhs.deviceName, lhs.modelIdentifier == rhs.modelIdentifier,
              lhs.runtimeVersion == rhs.runtimeVersion else { return false }
        if lhs.bootstrapPath == rhs.bootstrapPath { return true }
        guard let udid = bootstrapUDID(lhs.bootstrapPath) else { return false }
        return udid == bootstrapUDID(rhs.bootstrapPath)
    }

    private static func bootstrapUDID(_ path: String?) -> UUID? {
        guard let path, path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/")
        guard parts.count >= 7, !parts.contains("."), !parts.contains("..") else { return nil }
        let start = parts.count - 7
        guard parts[start] == "CoreSimulator", parts[start + 1] == "Devices",
              parts[start + 3] == "data", parts[start + 4] == "var", parts[start + 5] == "run",
              parts[start + 6] == "launchd_bootstrap.plist" else { return nil }
        return UUID(uuidString: String(parts[start + 2]))
    }

    private static func runtimeFamily(_ row: ProcessInfoRow) -> String? {
        guard let path = row.executable, path.hasPrefix("/"),
              let marker = path.range(of: "/CoreSimulator/Profiles/Runtimes/", options: .backwards) else { return nil }
        let suffix = path[marker.upperBound...]
        guard let separator = suffix.firstIndex(of: "/"),
              suffix[separator...] == "/Contents/Resources/RuntimeRoot/System/Library/CoreServices/\(row.name).app/\(row.name)" else { return nil }
        let runtime = suffix[..<separator]
        for family in ["iOS", "tvOS", "watchOS", "visionOS"] {
            if runtime == "\(family).simruntime" || (runtime.hasPrefix("\(family) ") && runtime.hasSuffix(".simruntime")) {
                return family
            }
        }
        return nil
    }

    private static func isIOSModel(_ model: String) -> Bool {
        for prefix in ["iPhone", "iPad", "iPod"] where model.hasPrefix(prefix) {
            let numbers = model.dropFirst(prefix.count).split(separator: ",", omittingEmptySubsequences: false)
            return numbers.count == 2 && numbers.allSatisfy { isDigits($0) }
        }
        return false
    }

    private static func isVersion(_ version: String) -> Bool {
        !version.isEmpty && version.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { isDigits($0) }
    }

    private static func isDigits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func titleMatches(_ title: String, device: Device) -> Bool {
        guard let name = device.name else { return false }
        if title == name { return true }
        guard let os = device.os else { return false }
        return [" — ", " – ", " - "].contains { title == "\(name)\($0)\(os)" }
    }
}
