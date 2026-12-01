import AppKit
import ServiceManagement

/// Apps that get killed the moment they launch.
private let blockedBundleIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]

private enum Key {
    static let enabled = "enabled"
    static let replacement = "replacement"          // optional path to an app to open instead
    static let didAutoRegister = "didAutoRegisterLoginItem"
    static let hideIcon = "hideMenuBarIcon"
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let defaults = UserDefaults.standard

    private var isEnabled: Bool {
        get { defaults.object(forKey: Key.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enabled); updateIcon() }
    }

    private var isIconHidden: Bool {
        get { defaults.bool(forKey: Key.hideIcon) }
        set { defaults.set(newValue, forKey: Key.hideIcon); statusItem.isVisible = !newValue }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = !isIconHidden
        updateIcon()

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appDidLaunch(_:)),
                       name: NSWorkspace.willLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidLaunch(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)

        // Register as a login item the first time we run.
        if !defaults.bool(forKey: Key.didAutoRegister) {
            try? SMAppService.mainApp.register()
            defaults.set(true, forKey: Key.didAutoRegister)
        }

        if isEnabled { killRunning() }
    }

    // MARK: Blocking

    @objc private func appDidLaunch(_ note: Notification) {
        guard isEnabled,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, blockedBundleIDs.contains(id) else { return }
        app.forceTerminate()
        openReplacement()
    }

    private func killRunning() {
        for app in NSWorkspace.shared.runningApplications
        where blockedBundleIDs.contains(app.bundleIdentifier ?? "") {
            app.forceTerminate()
        }
    }

    private func openReplacement() {
        guard let path = defaults.string(forKey: Key.replacement), !path.isEmpty else { return }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
    }

    // MARK: Menu

    private func updateIcon() {
        let name = isEnabled ? "music.note.slash" : "music.note"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "NoMusic")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !isEnabled
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggle = NSMenuItem(title: "Block Apple Music", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.state = isEnabled ? .on : .off
        toggle.target = self
        menu.addItem(toggle)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())

        let replacementTitle: String
        if let path = defaults.string(forKey: Key.replacement), !path.isEmpty {
            replacementTitle = "Open Instead: \(FileManager.default.displayName(atPath: path))…"
        } else {
            replacementTitle = "Open Instead…"
        }
        let replace = NSMenuItem(title: replacementTitle, action: #selector(chooseReplacement), keyEquivalent: "")
        replace.target = self
        menu.addItem(replace)

        if defaults.string(forKey: Key.replacement) != nil {
            let clear = NSMenuItem(title: "Clear Replacement", action: #selector(clearReplacement), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }

        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Hide Menu Bar Icon", action: #selector(hideIcon), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit NoMusic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func hideIcon() {
        let alert = NSAlert()
        alert.messageText = "Hide the NoMusic menu bar icon?"
        alert.informativeText = "NoMusic will keep running and blocking Apple Music in the background. "
            + "To bring the icon back, open NoMusic again from your Applications folder."
        alert.addButton(withTitle: "Hide Icon")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            isIconHidden = true
        }
    }

    /// Opening the app again (Finder, Spotlight, `open`) while it's running brings the icon back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isIconHidden { isIconHidden = false }
        return false
    }

    @objc private func toggleEnabled() {
        isEnabled.toggle()
        if isEnabled { killRunning() }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn't change login item"
            alert.informativeText = error.localizedDescription
                + "\n\nYou can add NoMusic manually in System Settings → General → Login Items."
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func chooseReplacement() {
        let panel = NSOpenPanel()
        panel.title = "Choose an app to open when Apple Music tries to launch"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: Key.replacement)
        }
    }

    @objc private func clearReplacement() {
        defaults.removeObject(forKey: Key.replacement)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
