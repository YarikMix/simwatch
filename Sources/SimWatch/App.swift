import AppKit
import Carbon
import ServiceManagement
import SimWatchCore

@main
struct SimWatchApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let observation = Observation()
    lazy var actions = DeviceActions(observation: observation)
    var actionTask: Task<Void, Never>?
    var monitor = Monitor()
    let alerts: Alerts

    init(alerts: Alerts = Alerts()) {
        self.alerts = alerts
        super.init()
    }
    var session = MenuSession(notificationsEnabled: UserDefaults.standard.bool(forKey: "notificationsEnabled"))
    var snapshot = Snapshot(devices: [], issues: ["observation.pending"])
    var state: MenuState { MenuState(snapshot: snapshot, now: Date()) }
    var statusItem: NSStatusItem!
    let menu = NSMenu()
    var settingsWindow: NSWindow?
    var notificationToggle: NSButton?
    var notificationLabel: NSTextField?
    var loginToggle: NSButton?
    var loginLabel: NSTextField?
    var observationLabel: NSTextField?
    var errorLabel: NSTextField?
    var settingsError: String?
    var notificationRequestError: String?
    var timer: Timer?
    var refreshing = false
    var refreshPending = false
    var sleeping = false
    var resumed = false
    var generation = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu
        updateStatus()
        alerts.onOpen = { [weak self] in self?.openSettings() }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let loginLaunch = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
        session.launch(isFirstLaunch: !UserDefaults.standard.bool(forKey: "hasLaunched"), isLoginLaunch: loginLaunch)
        if !loginLaunch { UserDefaults.standard.set(true, forKey: "hasLaunched") }
        if session.settingsVisible { showSettings() }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await refreshPreferences() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        actionTask?.cancel()
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc func willSleep() {
        sleeping = true
        resumed = true
        generation += 1
    }

    @objc func didWake() {
        sleeping = false
        resumed = true
        refresh()
    }

    func refresh() {
        guard !sleeping else { return }
        guard !refreshing else { refreshPending = true; return }
        refreshing = true
        let capturedGeneration = generation
        Task { @MainActor in
            let sample = await observation.capture()
            if !sleeping && capturedGeneration == generation {
                snapshot = sample
                let ids = monitor.update(sample, awakeSeconds: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000, resumed: resumed)
                resumed = false
                updateStatus()
                await refreshPreferences()
                // Сон во время await не должен превратить устаревший снимок в уведомление.
                if !sleeping && capturedGeneration == generation && session.canNotify {
                    alerts.names = Dictionary(uniqueKeysWithValues: sample.devices.map { ($0.id, $0.name ?? L("device.unknown")) })
                    let delivered = await alerts.deliver(ids, while: {
                        !self.sleeping && capturedGeneration == self.generation && self.session.canNotify
                    })
                    monitor.acknowledgeDelivery(delivered)
                    refreshSettings()
                }
            }
            refreshing = false
            if refreshPending {
                refreshPending = false
                refresh()
            }
        }
    }

    func refreshPreferences() async {
        session.authorization = await alerts.authorization()
        if session.authorization == .authorized { notificationRequestError = nil }
        refreshSettings()
    }

    @objc func openSettings() {
        session.reopen()
        showSettings()
        Task { await refreshPreferences() }
    }

    @objc func toggleNotifications() {
        session.notificationsEnabled = notificationToggle?.state == .on
        UserDefaults.standard.set(session.notificationsEnabled, forKey: "notificationsEnabled")
        notificationRequestError = nil
        Task { await requestNotificationAuthorization() }
    }

    func requestNotificationAuthorization() async {
        if session.notificationsEnabled {
            do { try await alerts.requestAuthorization() }
            catch { notificationRequestError = L("notifications.requestError") }
        }
        await refreshPreferences()
    }

    @objc func toggleLogin() {
        settingsError = nil
        Task {
            do {
                let service = SMAppService.mainApp
                if service.status == .enabled || service.status == .requiresApproval {
                    try await service.unregister()
                } else {
                    try service.register()
                }
            } catch {
                settingsError = L("login.error")
            }
            refreshSettings()
        }
    }

    @objc func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=io.github.yarikmix.simwatch") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quit() { NSApplication.shared.terminate(nil) }
}
