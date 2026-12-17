import AppKit
import ServiceManagement
import SimWatchCore

private let localizationBundle = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/SimWatch_SimWatch.bundle")) ?? Bundle.module

func L(_ key: String) -> String { localizationBundle.localizedString(forKey: key, value: nil, table: nil) }

func issueText(_ key: String) -> String {
    let text = L(key)
    return text == key ? L("observation.unknown") : text
}

@MainActor
extension AppDelegate {
    func updateStatus() {
        let state = state
        statusItem.isVisible = state.visible
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: L("app.title"))
        button.imagePosition = .imageLeading
        button.title = " " + (state.incomplete ? "?" : String(state.count)) + (state.warning ? " · " + L("window.absent") : "")
        button.contentTintColor = state.warning ? .systemOrange : nil
        button.setAccessibilityLabel(L("app.title") + button.title)
        button.toolTip = state.incomplete ? L("observation.incomplete") : L("app.title")
        refreshSettings()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.autoenablesItems = false
        menu.removeAllItems()
        let state = state
        func detail(_ text: String) {
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        detail(state.incomplete ? L("observation.incomplete") : String(format: L("devices.count"), state.count))
        for device in state.devices {
            menu.addItem(.separator())
            detail(device.name ?? L("device.unknown"))
            detail(deviceIdentity(device))
            if let os = device.os, os != "iOS" {
                detail(os)
            } else {
                detail(L("os.unknown"))
            }
            let window: String
            switch device.window {
            case .present: window = L("window.present")
            case .absent: window = L("window.absent")
            case .unknown: window = L("window.unknown")
            }
            detail(window)
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.day, .hour, .minute, .second]
            formatter.unitsStyle = .abbreviated
            let uptime = state.uptime(for: device).flatMap { formatter.string(from: $0) } ?? L("value.unknown")
            detail(String(format: L("device.uptime"), uptime))
            for (key, selector) in [("actions.show", #selector(showDevice)), ("actions.shutdown", #selector(shutdownDevice))] {
                let item = NSMenuItem(title: L(key), action: selector, keyEquivalent: "")
                item.target = self
                item.representedObject = device
                item.isEnabled = actionTask == nil
                menu.addItem(item)
            }
        }
        if actionTask != nil {
            let cancel = NSMenuItem(title: L("actions.cancel"), action: #selector(cancelDeviceAction), keyEquivalent: "")
            cancel.target = self
            menu.addItem(cancel)
        }
        for issue in snapshot.issues { detail(issueText(issue)) }
        menu.addItem(.separator())
        let settings = NSMenuItem(title: L("settings.title"), action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: L("app.quit"), action: #selector(self.quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func deviceIdentity(_ device: Device) -> String {
        String(format: L("device.identity"), device.id.udid.uuidString, device.id.pid)
    }

    @objc func showDevice(_ sender: NSMenuItem) {
        guard actionTask == nil, let device = sender.representedObject as? Device else { return }
        performDeviceAction(device, showing: true)
    }

    @objc func shutdownDevice(_ sender: NSMenuItem) {
        guard actionTask == nil, let device = sender.representedObject as? Device else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(format: L("actions.confirm.title"), device.name ?? L("device.unknown"))
        alert.informativeText = deviceIdentity(device) + "\n\n" + L("actions.confirm.body")
        alert.addButton(withTitle: L("actions.keepRunning"))
        alert.addButton(withTitle: L("actions.confirm.shutdown"))
        NSApplication.shared.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        performDeviceAction(device, showing: false)
    }

    @objc func cancelDeviceAction() { actionTask?.cancel() }

    private func performDeviceAction(_ device: Device, showing: Bool) {
        settingsError = nil
        actionTask = Task { @MainActor in
            defer {
                actionTask = nil
                refresh()
            }
            do {
                if showing { try await actions.show(device.id) }
                else { try await actions.shutdown(device.id) }
            } catch {
                let key = (error as? DeviceActionError)?.rawValue
                    ?? (error is CancellationError ? "actions.error.cancelled" : "actions.error.command")
                settingsError = L(key)
                refreshSettings()
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("actions.error.title")
                alert.informativeText = L(key)
                alert.addButton(withTitle: L("actions.close"))
                NSApplication.shared.activate()
                alert.runModal()
            }
        }
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 540), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = L("settings.title")
            window.isReleasedWhenClosed = false
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            stack.translatesAutoresizingMaskIntoConstraints = false
            let content = window.contentView!
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
                stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24)
            ])
            func label(_ text: String) -> NSTextField {
                let label = NSTextField(wrappingLabelWithString: text)
                label.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(label)
                label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                return label
            }
            _ = label(L("settings.intro"))
            observationLabel = label("")
            let notifications = NSButton(checkboxWithTitle: L("notifications.enable"), target: self, action: #selector(toggleNotifications))
            stack.addArrangedSubview(notifications)
            notificationToggle = notifications
            notificationLabel = label("")
            stack.addArrangedSubview(NSButton(title: L("notifications.settings"), target: self, action: #selector(openNotificationSettings)))
            let login = NSButton(checkboxWithTitle: L("login.enable"), target: self, action: #selector(toggleLogin))
            stack.addArrangedSubview(login)
            loginToggle = login
            loginLabel = label("")
            stack.addArrangedSubview(NSButton(title: L("login.settings"), target: self, action: #selector(openLoginSettings)))
            errorLabel = label("")
            errorLabel?.textColor = .systemRed
            let quit = NSButton(title: L("app.quit"), target: self, action: #selector(self.quit))
            quit.keyEquivalent = "q"
            quit.keyEquivalentModifierMask = [.command]
            stack.addArrangedSubview(quit)
            settingsWindow = window
            window.center()
        }
        refreshSettings()
        settingsWindow?.deminiaturize(nil)
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    func refreshSettings() {
        notificationToggle?.state = session.notificationsEnabled ? .on : .off
        let permission: String
        switch session.authorization {
        case .authorized: permission = L("notifications.authorized")
        case .denied: permission = L("notifications.denied")
        case .notDetermined: permission = L("notifications.notDetermined")
        }
        notificationLabel?.stringValue = permission
        let login = SMAppService.mainApp.status
        loginToggle?.state = login == .enabled ? .on : (login == .requiresApproval ? .mixed : .off)
        loginLabel?.stringValue = L(login == .enabled ? "login.enabled" : (login == .requiresApproval ? "login.approval" : "login.disabled"))
        observationLabel?.stringValue = snapshot.issues.isEmpty
            ? (state.count == 0 ? L("devices.empty") : String(format: L("devices.count"), state.count))
            : L("observation.incomplete") + "\n" + issueText(snapshot.issues[0])
        errorLabel?.stringValue = settingsError ?? notificationRequestError ?? alerts.lastError ?? ""
    }
}
