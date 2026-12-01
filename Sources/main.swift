import AppKit
import ServiceManagement

/// The bundle identifiers of the apps that NoMusic force-quits as soon as they launch.
///
/// `com.apple.Music` is the Music app on current macOS; `com.apple.iTunes` covers older
/// systems where iTunes still exists.
// A `private` declaration at file scope is visible to everything in this file and nothing outside it.
// A `Set` is used instead of an `Array` because `contains(_:)` on a set is a constant-time hash
// lookup, and the order of the IDs does not matter.
private let blockedBundleIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]

/// The `UserDefaults` keys NoMusic stores its settings under.
///
/// Keeping every key in one place stops a typo in one call site from silently reading
/// or writing a different setting.
// An `enum` with no cases is the idiomatic Swift namespace: unlike a `struct`, it cannot be
// instantiated by accident, so it can only hold `static` members like these.
private enum Key {
    /// Whether blocking is switched on. A missing value means "on".
    static let enabled = "enabled"
    /// The optional path to an app that NoMusic opens in place of Apple Music.
    static let replacement = "replacement"
    /// Whether NoMusic has already registered itself as a login item once.
    ///
    /// This is recorded so that a user who later turns "Launch at Login" off is not
    /// re-registered on the next launch.
    static let didAutoRegister = "didAutoRegisterLoginItem"
    /// Whether the user chose to hide the menu bar icon.
    static let hideIcon = "hideMenuBarIcon"
}

/// The object that runs the whole app: it owns the menu bar icon and its menu,
/// watches for Apple Music launching, and force-quits it.
///
/// It conforms to `NSApplicationDelegate` to receive app life-cycle events (launch, reopen),
/// and to `NSMenuDelegate` so it can rebuild the menu each time the user opens it.
// This is a `class`, not the usual Swift default of a `struct`, for two reasons:
// 1. AppKit delegate protocols are Objective-C protocols, which only classes that inherit from
//    `NSObject` can adopt.
// 2. AppKit keeps a *reference* to its delegate and calls back into that same object later.
//    A struct is a value type and would be copied, so the callbacks would reach a copy.
// `final` means no other class can subclass it. That documents intent and lets the compiler
// call its methods directly instead of through dynamic dispatch.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// The icon in the system menu bar, and the menu attached to it.
    // `NSStatusItem!` is an *implicitly unwrapped optional*. The status item can only be created
    // once the app has finished launching, so it cannot be set in `init`; but after that it always
    // exists. The `!` lets the rest of the class use it without unwrapping each time. The cost:
    // touching it before `applicationDidFinishLaunching(_:)` runs would crash.
    private var statusItem: NSStatusItem!

    /// The app's persistent settings store.
    private let defaults = UserDefaults.standard

    /// Whether NoMusic currently blocks Apple Music. Defaults to `true` on first run.
    ///
    /// Setting it saves the value and refreshes the menu bar icon to match.
    // This is a *computed property*: it stores nothing itself. `get` and `set` run every time it is
    // read or written, so the value always comes straight from `UserDefaults`.
    private var isEnabled: Bool {
        get {
            // `object(forKey:)` returns `Any?` — `nil` when the key was never set.
            // `as? Bool` tries to cast that to a `Bool` and yields `nil` if it is missing or the
            // wrong type. `?? true` (nil-coalescing) then supplies the fallback.
            // `bool(forKey:)` is not used here because it returns `false` for a missing key, and
            // blocking should be on by default.
            defaults.object(forKey: Key.enabled) as? Bool ?? true
        }
        set {
            // Inside a setter, Swift provides the incoming value as the implicit name `newValue`.
            defaults.set(newValue, forKey: Key.enabled)
            updateIcon()
        }
    }

    /// Whether the menu bar icon is hidden. Defaults to `false`.
    ///
    /// Setting it saves the value and shows or hides the icon immediately.
    private var isIconHidden: Bool {
        // Here a missing key *should* mean `false` (icon visible), so `bool(forKey:)` is exactly right.
        get { defaults.bool(forKey: Key.hideIcon) }
        set { defaults.set(newValue, forKey: Key.hideIcon); statusItem.isVisible = !newValue }
    }

    /// Sets up the menu bar icon, starts watching for app launches, registers as a login item
    /// on first run, and quits Apple Music if it is already open.
    ///
    /// AppKit calls this once, after the app has started and before it handles any events.
    /// - Parameter notification: The launch notification. Not used.
    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // The menu starts empty. Because this object is its delegate, AppKit calls
        // `menuNeedsUpdate(_:)` just before showing it, and that method fills it in.
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.isVisible = !isIconHidden
        updateIcon()

        // App launches are announced on the *workspace's* notification center, not on
        // `NotificationCenter.default` — observers registered on the default center never hear them.
        // The selector-based API calls an `@objc` method by name when the notification fires.
        // Both "will launch" and "did launch" are observed so Apple Music is caught as early as
        // possible; if the first one already killed it, the second one does no harm.
        // There is no matching `removeObserver` because this object lives as long as the app does,
        // and since macOS 10.11 the center no longer calls deallocated observers anyway.
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(appDidLaunch(_:)),
                       name: NSWorkspace.willLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidLaunch(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)

        // Register as a login item the first time we run.
        if !defaults.bool(forKey: Key.didAutoRegister) {
            // `register()` is a throwing function. `try?` turns a thrown error into `nil` and
            // discards it: if registration fails here, the user can still turn it on from the
            // menu, which does report the error.
            try? SMAppService.mainApp.register()
            defaults.set(true, forKey: Key.didAutoRegister)
        }

        // Apple Music may already have been open before NoMusic started.
        if isEnabled { killRunning() }
    }

    // MARK: Blocking

    /// Force-quits the app in a launch notification if it is a blocked app and blocking is on,
    /// then opens the replacement app if one is set.
    /// - Parameter note: A workspace "will launch" or "did launch" notification. Its `userInfo`
    ///   holds the launching `NSRunningApplication`.
    // `@objc` exposes this method to the Objective-C runtime. `#selector` and the notification
    // center look methods up by name at run time, which only works for `@objc` methods.
    @objc private func appDidLaunch(_ note: Notification) {
        // `guard` is Swift's early exit: every condition must pass, or the `else` branch runs and
        // must leave the scope. It avoids nesting the real work inside several `if` blocks, and the
        // constants it unwraps (`app`, `id`) stay available for the rest of the function.
        // The conditions, separated by commas, are checked in order:
        // - `userInfo` is optional (`?.`), and its values are typed `Any`, so `as?` casts the entry
        //   to `NSRunningApplication`, giving `nil` if it is missing or the wrong type.
        // - `bundleIdentifier` is optional too; `let id =` unwraps it.
        guard isEnabled,
              let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, blockedBundleIDs.contains(id) else { return }
        // `forceTerminate()` kills the process outright, like Force Quit, rather than asking it to
        // quit politely (which Music could delay or ignore).
        app.forceTerminate()
        openReplacement()
    }

    /// Force-quits every blocked app that is currently running.
    private func killRunning() {
        // A `for … where` loop only runs its body for elements that satisfy the `where` clause —
        // a compact alternative to an `if` inside the loop.
        // `bundleIdentifier` is optional; `?? ""` substitutes an empty string, which is never in
        // the blocked set, so apps without an identifier are skipped.
        for app in NSWorkspace.shared.runningApplications
        where blockedBundleIDs.contains(app.bundleIdentifier ?? "") {
            app.forceTerminate()
        }
    }

    /// Opens the user's chosen replacement app, if one is set.
    private func openReplacement() {
        // `if let`/`guard let` can unwrap and test in one statement: this continues only when a
        // path is stored *and* it is not an empty string.
        guard let path = defaults.string(forKey: Key.replacement), !path.isEmpty else { return }
        // Swift's `String` has no tilde expansion (`~` → home folder), but Foundation's `NSString`
        // does. `as NSString` bridges the value across for free.
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        // `.init()` is an *implicit member expression*: Swift knows the parameter's type is
        // `NSWorkspace.OpenConfiguration`, so this is shorthand for
        // `NSWorkspace.OpenConfiguration()` with default options.
        // The trailing closure is the completion handler. It receives the launched app and an
        // optional error; `_, _` ignores both because there is nothing useful to do on failure.
        // If the app is already running, it is brought to the front instead of launched again,
        // so being called twice for one Music launch is harmless.
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
    }

    // MARK: Menu

    /// Shows a crossed-out note in the menu bar while blocking is on, and a dimmed plain note while it is off.
    private func updateIcon() {
        let name = isEnabled ? "music.note.slash" : "music.note"
        // `NSImage(systemSymbolName:)` is a *failable* initializer: it returns `NSImage?`, which
        // is `nil` if no SF Symbol has that name.
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "NoMusic")
        // `?.` is optional chaining: the assignment only happens when `image` is not `nil`.
        // A template image is drawn using only its shape, and macOS colors it to match the menu
        // bar, so it stays readable in both light and dark mode.
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !isEnabled
    }

    /// Rebuilds the menu from scratch just before it opens.
    ///
    /// Building it at open time means every checkmark and title reflects the current settings,
    /// with no need to keep menu items in sync as they change.
    /// - Parameter menu: The status item's menu, about to be shown.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // When a menu item is chosen, AppKit sends its `action` message to its `target`.
        // Setting `target = self` sends it straight to this object. Without a target, AppKit would
        // search the responder chain, which does not include this delegate, and the item would be
        // greyed out as unhandled.
        let toggle = NSMenuItem(title: "Block Apple Music", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.state = isEnabled ? .on : .off
        toggle.target = self
        menu.addItem(toggle)

        // The login-item status is read from the system, not from `UserDefaults`, because the
        // user can also change it in System Settings.
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())

        // A `let` constant may be declared without a value, as long as every path assigns it exactly
        // once before use. The compiler checks this ("definite initialization").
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
        // This item has no target on purpose: the responder chain delivers `terminate(_:)` to
        // `NSApplication`, which quits the app.
        menu.addItem(NSMenuItem(title: "Quit NoMusic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// Asks the user to confirm, then hides the menu bar icon.
    ///
    /// The alert explains how to get the icon back, since a hidden icon leaves no visible way
    /// to reach the menu.
    @objc private func hideIcon() {
        let alert = NSAlert()
        alert.messageText = "Hide the NoMusic menu bar icon?"
        alert.informativeText = "NoMusic will keep running and blocking Apple Music in the background. "
            + "To bring the icon back, open NoMusic again from your Applications folder."
        alert.addButton(withTitle: "Hide Icon")
        alert.addButton(withTitle: "Cancel")
        // NoMusic is a background (accessory) app, so it is never the active app on its own.
        // Without activating first, the alert could open behind other apps' windows.
        NSApp.activate()
        // `runModal()` blocks until the user clicks a button, then returns which one.
        // Buttons are numbered in the order they were added, so "first" is "Hide Icon".
        if alert.runModal() == .alertFirstButtonReturn {
            isIconHidden = true
        }
    }

    /// Shows the menu bar icon again when the user opens NoMusic while it is already running
    /// (from Finder, Spotlight, or `open`).
    /// - Parameters:
    ///   - sender: The application object.
    ///   - flag: Whether the app has any visible windows. NoMusic never does.
    /// - Returns: `false`, so AppKit skips its default reopen behavior of opening a new window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if isIconHidden { isIconHidden = false }
        return false
    }

    /// Switches blocking on or off, and quits Apple Music right away when switching on.
    @objc private func toggleEnabled() {
        // `toggle()` on a computed property reads it through the getter and writes it back through
        // the setter, so the setter's side effects (saving and updating the icon) still run.
        isEnabled.toggle()
        if isEnabled { killRunning() }
    }

    /// Registers NoMusic as a login item, or unregisters it if it already is.
    ///
    /// If macOS refuses, an alert shows the error and how to add the login item by hand.
    @objc private func toggleLogin() {
        // `do`/`catch` is Swift's error handling. Any `try` call in the `do` block that throws jumps
        // straight to `catch`, where the thrown value is available as the implicit name `error`.
        // Unlike `try?`, this keeps the error so it can be shown to the user.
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

    /// Lets the user pick an app to open whenever Apple Music is blocked, and saves its path.
    @objc private func chooseReplacement() {
        let panel = NSOpenPanel()
        panel.title = "Choose an app to open when Apple Music tries to launch"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        // `.application` is a `UTType` (uniform type identifier). Limiting the panel to it means
        // only apps can be selected.
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        NSApp.activate()
        // Proceed only if the user clicked Open *and* a URL was chosen (`panel.url` is optional).
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: Key.replacement)
        }
    }

    /// Forgets the replacement app, so blocking Apple Music opens nothing in its place.
    @objc private func clearReplacement() {
        defaults.removeObject(forKey: Key.replacement)
    }
}

// In a file named `main.swift`, top-level code is the program's entry point and runs from top
// to bottom. That is why this app has no `@main` attribute.

/// The shared application object that runs AppKit's event loop.
let app = NSApplication.shared

/// The app delegate, held in a global so it stays alive for the program's lifetime.
// `NSApplication.delegate` is a *weak* reference: it does not keep the delegate alive. Without
// this strong global, the delegate would be deallocated right after the assignment below and the
// app would never receive any callbacks.
let delegate = AppDelegate()
app.delegate = delegate
// `.accessory` gives the app no Dock icon and no menu bar of its own — only the status item.
app.setActivationPolicy(.accessory)
// Starts the event loop. This call never returns while the app is running.
app.run()
