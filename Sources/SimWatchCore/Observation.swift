import CoreGraphics
import Darwin
import Foundation

struct LaunchMetadata: Sendable {
    let executable: String
    let bootstrapPath: String?
    let simulatorUDID: UUID?
    let deviceName: String?
    let modelIdentifier: String?
    let runtimeVersion: String?

    static func parse(_ bytes: [UInt8]) -> LaunchMetadata? {
        guard bytes.count >= MemoryLayout<Int32>.size else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard argc > 0, argc <= bytes.count - MemoryLayout<Int32>.size else { return nil }
        var offset = MemoryLayout<Int32>.size
        func field() -> ArraySlice<UInt8>? {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { return nil }
            let value = bytes[offset..<end]
            offset = end + 1
            return value
        }
        guard let path = field(), let executable = String(bytes: path, encoding: .utf8),
              executable.hasPrefix("/") else { return nil }
        while offset < bytes.count, bytes[offset] == 0 { offset += 1 }
        let isLaunchd = executable.hasSuffix("/launchd_sim")
        var bootstrap: String?
        for index in 0..<argc {
            guard let argument = field() else { return nil }
            if isLaunchd, index == 1 {
                guard let value = String(bytes: argument, encoding: .utf8) else { return nil }
                bootstrap = value
            }
        }

        var values: [String: String] = [:]
        if isLaunchd {
            // Декодируем только разрешённые поля; остальные аргументы и окружение не сохраняем.
            let keys = ["SIMULATOR_UDID=", "SIMULATOR_DEVICE_NAME=", "SIMULATOR_MODEL_IDENTIFIER=", "SIMULATOR_RUNTIME_VERSION="]
            while offset < bytes.count {
                guard let entry = field() else { return nil }
                if entry.isEmpty { break }
                for key in keys where entry.starts(with: key.utf8) {
                    guard values[key] == nil,
                          let value = String(bytes: entry.dropFirst(key.utf8.count), encoding: .utf8) else { return nil }
                    values[key] = value
                }
            }
        }
        let udid = values["SIMULATOR_UDID="].flatMap(UUID.init(uuidString:))
        if values["SIMULATOR_UDID="] != nil, udid == nil { return nil }
        return LaunchMetadata(
            executable: executable, bootstrapPath: bootstrap, simulatorUDID: udid,
            deviceName: values["SIMULATOR_DEVICE_NAME="], modelIdentifier: values["SIMULATOR_MODEL_IDENTIFIER="],
            runtimeVersion: values["SIMULATOR_RUNTIME_VERSION="]
        )
    }
}

public actor Observation {
    private let sample: @Sendable () -> Snapshot

    public init() {
        sample = Self.systemSnapshot
    }

    init(sample: @escaping @Sendable () -> Snapshot) {
        self.sample = sample
    }

    public func capture() async -> Snapshot {
        // До конца синхронной выборки нет await: актор не допускает перекрытия снимков.
        sample()
    }

    private static func systemSnapshot() -> Snapshot {
        var issues: Set<String> = []
        guard let initial = processRows(issues: &issues) else {
            return Snapshot(devices: [], issues: issues.sorted())
        }
        guard initial.contains(where: { $0.name == "launchd_sim" }) else {
            return Snapshot(devices: [], issues: issues.sorted())
        }
        let byPID = initial.reduce(into: [Int32: ProcessInfoRow]()) { $0[$1.pid] = $1 }
        var rows: [ProcessInfoRow] = []
        rows.reserveCapacity(initial.count)
        var inspected: Set<Int32> = []
        for row in initial {
            let relevant = row.name == "launchd_sim" || Devices.frontendNames.contains(row.name)
                || (Devices.runtimePrograms.contains(row.name) && Devices.launchAncestor(of: row, in: byPID) != nil)
            guard relevant else {
                rows.append(row)
                continue
            }
            inspected.insert(row.pid)
            guard let metadata = arguments(for: row.pid) else {
                issues.insert("observation.processMetadataUnavailable")
                rows.append(row)
                continue
            }
            rows.append(ProcessInfoRow(
                uid: row.uid, pid: row.pid, parentPID: row.parentPID, startedMicros: row.startedMicros, name: row.name,
                executable: metadata.executable, bootstrapPath: metadata.bootstrapPath, simulatorUDID: metadata.simulatorUDID,
                deviceName: metadata.deviceName, modelIdentifier: metadata.modelIdentifier, runtimeVersion: metadata.runtimeVersion
            ))
        }
        let owners = Set(rows.lazy.filter(Devices.isFrontend).map(\.pid))
        let windows: [WindowInfoRow]? = owners.isEmpty ? [] : windowRows(owners: owners)

        for index in rows.indices where inspected.contains(rows[index].pid) {
            let row = rows[index]
            guard let current = bsdInfo(row.pid), current.pbi_uid == row.uid,
                  Int32(current.pbi_ppid) == row.parentPID, startedMicros(current) == row.startedMicros else {
                // Смена PID или выход во время выборки не должны давать ложный ноль или чужое окно.
                rows[index] = ProcessInfoRow(
                    uid: row.uid, pid: row.pid, parentPID: row.parentPID, startedMicros: row.startedMicros, name: row.name
                )
                issues.insert("observation.processChanged")
                continue
            }
        }
        let snapshot = Devices.classify(
            processes: rows, windows: windows,
            processListComplete: !issues.contains("observation.processListIncomplete")
        )
        issues.formUnion(snapshot.issues)
        return Snapshot(devices: snapshot.devices, issues: issues.sorted())
    }

    private static func processRows(issues: inout Set<String>) -> [ProcessInfoRow]? {
        let uid = getuid()
        let stride = MemoryLayout<Int32>.stride
        let required = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard required > 0 else {
            issues.insert("observation.processListUnavailable")
            return nil
        }
        var pids = [Int32](repeating: 0, count: Int(required) / stride + 16)
        let capacity = pids.count * stride
        let received = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), uid, $0.baseAddress, Int32($0.count))
        }
        guard received > 0, Int(received) < capacity, Int(received) % stride == 0 else {
            issues.insert("observation.processListUnavailable")
            return nil
        }
        var rows: [ProcessInfoRow] = []
        for pid in pids.prefix(Int(received) / stride) where pid > 0 {
            guard let info = bsdInfo(pid) else {
                if errno != ESRCH && errno != ENOENT { issues.insert("observation.processListIncomplete") }
                continue
            }
            guard info.pbi_uid == uid else { continue }
            let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let fallback = name.isEmpty
                ? withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } : name
            rows.append(ProcessInfoRow(
                uid: uid, pid: pid, parentPID: Int32(info.pbi_ppid), startedMicros: startedMicros(info), name: fallback
            ))
        }
        return rows
    }

    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    private static func startedMicros(_ info: proc_bsdinfo) -> UInt64 {
        info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func arguments(for pid: Int32) -> LaunchMetadata? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size >= MemoryLayout<Int32>.size else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let result = bytes.withUnsafeMutableBytes {
            sysctl(&mib, UInt32(mib.count), $0.baseAddress, &size, nil, 0)
        }
        guard result == 0, size <= bytes.count else { return nil }
        bytes.removeLast(bytes.count - size)
        return LaunchMetadata.parse(bytes)
    }

    private static func windowRows(owners: Set<Int32>) -> [WindowInfoRow]? {
        // optionAll включает свёрнутые, скрытые окна и окна других рабочих столов, без снимков экрана.
        guard let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var rows: [WindowInfoRow] = []
        for window in windows {
            guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owners.contains(owner) else { continue }
            rows.append(WindowInfoRow(
                ownerPID: owner, layer: (window[kCGWindowLayer as String] as? NSNumber)?.intValue,
                title: window[kCGWindowName as String] as? String,
                isOnScreen: (window[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue
            ))
        }
        return rows
    }
}
