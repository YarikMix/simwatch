import AppKit
import Foundation
import Security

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

    static func locate() throws -> ActionTools {
        // Только явное действие: не используем PATH, xcode-select или переменные выбора SDK.
        let app = URL(fileURLWithPath: "/Applications/Xcode.app").resolvingSymlinksInPath()
        let tools = ActionTools(developerDirectory: app.appendingPathComponent("Contents/Developer"))
        guard signed(app, requirement: #"anchor apple and identifier "com.apple.dt.Xcode""#),
              tools.simctl.resolvingSymlinksInPath().path.hasPrefix(tools.developerDirectory.path + "/"),
              tools.simulator.resolvingSymlinksInPath().path.hasPrefix(tools.developerDirectory.path + "/"),
              FileManager.default.isExecutableFile(atPath: tools.simctl.path),
              signed(tools.simctl, requirement: "anchor apple"),
              signed(tools.simulator, requirement: #"anchor apple and identifier "com.apple.iphonesimulator""#) else {
            throw DeviceActionError.missingSDK
        }
        return tools
    }

    private static func signed(_ url: URL, requirement: String) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
              let code, let rule else { return false }
        // Проверяем исполняемый код каждого инструмента отдельно, без обхода ресурсов всего Xcode.
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSDoNotValidateResources | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }
}

struct ActionCommand: Sendable {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
    let deadline: ContinuousClock.Instant
    fileprivate let action: ActionDeadline

    func launch<T>(_ operation: () throws -> T) throws -> T {
        try action.launch(before: deadline, operation)
    }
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

    public init(observation: Observation) {
        self.init(
            capture: { await observation.capture() },
            locateTools: { try ActionTools.locate() },
            run: { try await CommandExecution.run($0) }
        )
    }

    public func show(_ id: DeviceID) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try await bounded { action in try await perform(id, showing: true, deadline: deadline, action: action) }
    }

    public func shutdown(_ id: DeviceID) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try await bounded { action in try await perform(id, showing: false, deadline: deadline, action: action) }
    }

    private func perform(_ id: DeviceID, showing: Bool, deadline: ContinuousClock.Instant, action: ActionDeadline) async throws {
        try Task.checkCancellation()
        let initial = try Self.selected(id, in: await capture())
        if showing, initial.window == .unknown { throw DeviceActionError.windowUnknown }
        try Task.checkCancellation()
        let tools = try await locateTools()
        try Task.checkCancellation()
        let environment = [
            "HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "DEVELOPER_DIR": tools.developerDirectory.path
        ]
        let listing = try await run(ActionCommand(
            executable: tools.simctl, arguments: ["--set", "default", "list", "devices", "--json"],
            environment: environment, deadline: deadline, action: action
        ))
        let booted = try Self.validateDefaultTarget(id.udid, data: listing)
        try Task.checkCancellation()
        let current = try Self.selected(id, in: await capture())
        if showing, current.window == .unknown || (current.window == .present && booted.count != 1) {
            throw DeviceActionError.windowUnknown
        }
        try Task.checkCancellation()
        let command = showing
            ? ActionCommand(
                executable: URL(fileURLWithPath: "/usr/bin/open"),
                arguments: ["-a", tools.simulator.path, "--args", "-CurrentDeviceUDID", id.udid.uuidString],
                environment: environment, deadline: deadline, action: action
            )
            : ActionCommand(
                executable: tools.simctl, arguments: ["--set", "default", "shutdown", id.udid.uuidString],
                environment: environment, deadline: deadline, action: action
            )
        _ = try await run(command)
        while true {
            try Task.checkCancellation()
            let sample = await capture()
            try Task.checkCancellation()
            // Неполный список не доказывает исчезновение устройства.
            guard sample.issues.isEmpty else { throw DeviceActionError.observationIncomplete }
            if showing {
                if try Self.selected(id, in: sample).window == .present { return }
            } else {
                let matches = sample.devices.filter { $0.id.udid == id.udid || $0.id.pid == id.pid }
                if matches.isEmpty { return }
                _ = try Self.selected(id, in: sample)
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    private static func selected(_ id: DeviceID, in sample: Snapshot) throws -> Device {
        guard sample.issues.allSatisfy({
            $0 == "observation.windowsUnavailable" || $0 == "observation.deviceMetadataUnavailable"
        }) else { throw DeviceActionError.observationIncomplete }
        let matches = sample.devices.filter { $0.id.udid == id.udid }
        guard matches.count <= 1 else { throw DeviceActionError.ambiguousDevice }
        guard let device = matches.first, device.id == id,
              !sample.devices.contains(where: { $0.id.pid == id.pid && $0.id != id }) else {
            throw DeviceActionError.staleDevice
        }
        return device
    }

    private static func validateDefaultTarget(_ udid: UUID, data: Data) throws -> Set<UUID> {
        struct Listing: Decodable {
            struct Entry: Decodable {
                let udid: UUID
                let state: String
                let isAvailable: Bool
            }
            let devices: [String: [Entry]]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw DeviceActionError.commandFailed }
        let matches = listing.devices.flatMap { runtime, devices in
            devices.filter { $0.udid == udid }.map { (runtime, $0) }
        }
        guard matches.count <= 1 else { throw DeviceActionError.ambiguousDevice }
        guard let (runtime, device) = matches.first,
              runtime.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-"),
              device.state == "Booted", device.isAvailable else { throw DeviceActionError.notInDefaultSet }
        return Set(listing.devices.values.flatMap { $0 }.filter { $0.state == "Booted" }.map(\.udid))
    }

    private func bounded(_ operation: @escaping @Sendable (ActionDeadline) async throws -> Void) async throws {
        let deadline = ActionDeadline()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                deadline.start(continuation, timeout: timeout) { try await operation(deadline) }
            }
        } onCancel: {
            deadline.finish(.failure(CancellationError()))
        }
    }
}

// Неструктурированная гонка нужна, чтобы зависшее чтение SDK не задержало возврат по тайм-ауту.
fileprivate final class ActionDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var continuation: CheckedContinuation<Void, Error>?
    private var tasks: [Task<Void, Never>] = []

    func start(
        _ continuation: CheckedContinuation<Void, Error>, timeout: Duration,
        operation: @escaping @Sendable () async throws -> Void
    ) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        self.continuation = continuation
        lock.unlock()
        let work = Task {
            do {
                try Task.checkCancellation()
                try await operation()
                self.finish(.success(()))
            } catch { self.finish(.failure(error)) }
        }
        let timer = Task {
            do {
                try await Task.sleep(for: timeout)
                self.finish(.failure(DeviceActionError.timedOut))
            } catch {}
        }
        lock.lock()
        let finished = result != nil
        if !finished { tasks = [work, timer] }
        lock.unlock()
        if finished { Task.detached { work.cancel(); timer.cancel() } }
    }

    func launch<T>(before deadline: ContinuousClock.Instant, _ operation: () throws -> T) throws -> T {
        lock.lock()
        let stopped = result
        let expired = ContinuousClock.now >= deadline
        // Допуск под lock считается началом полёта; зависший spawn не задерживает finish.
        lock.unlock()
        if let stopped {
            try stopped.get()
            throw CancellationError()
        }
        guard !expired else { throw DeviceActionError.timedOut }
        return try operation()
    }

    func finish(_ result: Result<Void, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        let tasks = tasks
        self.tasks = []
        lock.unlock()
        continuation?.resume(with: result)
        Task.detached { tasks.forEach { $0.cancel() } }
    }
}

enum CommandExecution {
    static func run(_ command: ActionCommand) async throws -> Data {
        try Task.checkCancellation()
        if command.executable.path == "/usr/bin/open" {
            let expected = URL(fileURLWithPath: command.arguments[1]).resolvingSymlinksInPath()
            let compatible = await MainActor.run {
                NSWorkspace.shared.runningApplications.allSatisfy { app in
                    guard app.bundleIdentifier == "com.apple.iphonesimulator"
                        || Devices.frontendNames.contains(app.localizedName ?? "") else { return true }
                    return app.bundleURL?.resolvingSymlinksInPath() == expected
                }
            }
            guard compatible else { throw DeviceActionError.windowUnknown }
        }
        let child = ActionChild()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                child.start(command, continuation: continuation)
            }
        } onCancel: {
            child.finish(.failure(CancellationError()))
        }
    }
}

// Весь изменяемый жизненный цикл собственного CLI защищён одним lock; чужие PID не используются.
private final class ActionChild: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private let output = Pipe()
    private var continuation: CheckedContinuation<Data, Error>?
    private var finished = false
    private var data: Data?
    private var status: Int32?

    func start(_ command: ActionCommand, continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            self?.record(status: process.terminationStatus)
        }
        do {
            try command.launch {
                do { try process.run() }
                catch { throw DeviceActionError.commandFailed }
            }
        } catch {
            lock.unlock()
            finish(.failure(error))
            return
        }
        try? output.fileHandleForWriting.close()
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { self.readOutput() }
    }

    private func readOutput() {
        defer { try? output.fileHandleForReading.close() }
        do {
            var received = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 65_536), !chunk.isEmpty {
                guard received.count + chunk.count <= 4_194_304 else {
                    finish(.failure(DeviceActionError.commandFailed))
                    return
                }
                received.append(chunk)
            }
            lock.lock()
            data = received
            let status = status
            lock.unlock()
            if let status { finish(status == 0 ? .success(received) : .failure(DeviceActionError.commandFailed)) }
        } catch { finish(.failure(DeviceActionError.commandFailed)) }
    }

    private func record(status: Int32) {
        lock.lock()
        self.status = status
        let data = data
        lock.unlock()
        if let data { finish(status == 0 ? .success(data) : .failure(DeviceActionError.commandFailed)) }
    }

    func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation
        self.continuation = nil
        // Отмена не отменяет уже принятую simctl команду; не ждём завершения helper.
        if case .failure = result, process.isRunning { process.terminate() }
        lock.unlock()
        continuation?.resume(with: result)
    }
}
