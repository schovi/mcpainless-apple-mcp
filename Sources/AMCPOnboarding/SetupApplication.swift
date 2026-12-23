import AppKit
import SwiftUI
import AMCPCore
import AMCPIPC
import Combine

public enum AppLauncher {
    /// Opens the app bundle through LaunchServices. LaunchServices inherits no environment, so AMCP's path overrides are passed on.
    public static func open(_ applicationURL: URL, arguments: [String] = [], newInstance: Bool = false, background: Bool = false) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var options = (newInstance ? ["-n"] : []) + (background ? ["-g"] : [])
        for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("AMCP_") { options += ["--env", "\(key)=\(value)"] }
        options.append(applicationURL.path)
        if !arguments.isEmpty { options += ["--args"] + arguments }
        process.arguments = options
        try? process.run()
        process.waitForExit()
    }
    /// True when a settings window or menu bar process of this bundle already runs. The headless service does not count.
    public static func interfaceIsRunning() -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: SetupBundle.identifier).contains {
            $0.processIdentifier != getpid() && $0.activationPolicy != .prohibited
        }
    }
}

@MainActor
public enum SetupApplication {
    /// `showWindow` false starts with only the menu bar item; the service launches the app that way at login.
    public static func run(paths: DataPaths, applicationURL: URL, showWindow: Bool = true) {
        let application = NSApplication.shared
        // No Dock icon: the window and the menu bar item are the app's whole surface.
        application.setActivationPolicy(.accessory)
        let delegate: SetupDelegate
        do { delegate = try SetupDelegate(paths: paths, applicationURL: applicationURL, showWindowAtLaunch: showWindow) }
        catch {
            let alert = NSAlert()
            alert.messageText = "AMCP could not load its settings."
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        application.delegate = delegate
        ExecutableWatch.start { relaunchAfterUpdate(applicationURL) }
        withExtendedLifetime(delegate) { application.run() }
    }
    /// An update replaced this app while it ran. The old process fails every permission check, so the new app takes over.
    private nonisolated static func relaunchAfterUpdate(_ applicationURL: URL) {
        let executable = applicationURL.appendingPathComponent("Contents/MacOS/amcpd").path
        // The installer moves the new bundle into place a moment after it removes the old one.
        for _ in 0..<50 where !FileManager.default.isExecutableFile(atPath: executable) { Thread.sleep(forTimeInterval: 0.2) }
        // The status item owns a window too; only a window that can become main is the settings window.
        let windowOpen = DispatchQueue.main.sync { MainActor.assumeIsolated { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain } } }
        AppLauncher.open(applicationURL, arguments: windowOpen ? [] : ["--menubar"], newInstance: true, background: !windowOpen)
        exit(0)
    }
}

@MainActor
private final class SetupDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let model: SetupModel
    private let showWindowAtLaunch: Bool
    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusLine: NSMenuItem?
    private var observers: Set<AnyCancellable> = []

    init(paths: DataPaths, applicationURL: URL, showWindowAtLaunch: Bool) throws {
        model = try SetupModel(paths: paths, applicationURL: applicationURL)
        self.showWindowAtLaunch = showWindowAtLaunch
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "AMCP Settings"
        window.contentViewController = NSHostingController(rootView: SetupView(model: model, quit: { [weak self] in self?.quitEverything() }))
        window.contentMinSize = NSSize(width: 620, height: 680)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("AMCPSetup")
        window.center()
        self.window = window
        buildMenu()
        model.$settings.map(\.showInMenuBar).removeDuplicates().sink { [weak self] in self?.showStatusItem($0) }.store(in: &observers)
        model.$serviceRunning.sink { [weak self] in self?.statusLine?.title = $0 ? "Service running" : "Service not running" }.store(in: &observers)
        if showWindowAtLaunch { showWindow() }
        // Status checks never prompt for consent. A stopped service starts here, so no manual step is needed after an install.
        Task { await model.startServiceIfStopped() }
    }
    private func showStatusItem(_ visible: Bool) {
        if visible, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "app.connected.to.app.below.fill", accessibilityDescription: "AMCP")
            let menu = NSMenu()
            menu.delegate = self
            statusLine = menu.addItem(withTitle: model.serviceRunning ? "Service running" : "Service not running", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Settings…", action: #selector(showWindow), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit AMCP", action: #selector(quitEverything), keyEquivalent: "").target = self
            item.menu = menu
            statusItem = item
        } else if !visible, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil; statusLine = nil
        }
    }
    func menuWillOpen(_ menu: NSMenu) { Task { await model.checkAccess() } }
    /// Stops the service, then the app. Closing the window never does this.
    @objc private func quitEverything() {
        Task {
            await model.stopService()
            if model.error == nil { NSApp.terminate(nil) } else { showWindow() }
        }
    }
    // Without the menu bar item a closed window leaves nothing to click, so the app process ends. The service keeps running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !model.settings.showInMenuBar }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    @objc private func showWindow() { window?.makeKeyAndOrderFront(nil); NSApp.activate() }
    @objc private func saveSelections() { Task { await model.save() } }
    @objc private func checkAccess() { Task { await model.checkAccess() } }
    @objc private func startService() { Task { await model.startService() } }
    @objc private func requestReminders() { Task { await model.requestReminders() } }
    @objc private func openRemindersSettings() { model.openSettings(.reminders) }
    @objc private func openFullDiskAccess() { model.openSettings(.fullDiskAccess) }
    @objc private func revealApplication() { model.revealApplication() }
    @objc private func copyDaemonPath() { model.copyDaemonPath() }
    @objc private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "Set up AMCP"
        alert.informativeText = "Choose apps and save your selections. Request Reminders access only if you selected it. Add AMCP.app in Privacy & Security → Full Disk Access for Notes or Messages. Start or restart the service, then check access. Closing or quitting setup keeps the background service running."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(requestReminders), #selector(openRemindersSettings): model.canRequest(.reminders)
        case #selector(openFullDiskAccess): model.canOpenFullDiskAccess
        case #selector(startService), #selector(checkAccess): !model.busy && !model.hasUnsavedChanges
        case #selector(saveSelections): !model.busy
        default: true
        }
    }
    private func buildMenu() {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let child = NSMenu(title: title)
            item.submenu = child; menu.addItem(item)
            return child
        }
        func add(_ title: String, _ action: Selector, _ key: String, to target: NSMenu, owner: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = owner
            target.addItem(item)
        }
        let app = submenu("AMCP")
        add("About AMCP", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", to: app)
        app.addItem(.separator())
        add("Settings…", #selector(showWindow), ",", to: app, owner: self)
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services"); app.addItem(services); NSApp.servicesMenu = services.submenu
        app.addItem(.separator())
        add("Hide AMCP", #selector(NSApplication.hide(_:)), "h", to: app)
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]; app.addItem(hideOthers)
        add("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", to: app)
        app.addItem(.separator())
        add("Quit AMCP", #selector(quitEverything), "q", to: app, owner: self)
        add("Close", #selector(NSWindow.performClose(_:)), "w", to: submenu("File"))
        let edit = submenu("Edit")
        add("Copy", #selector(NSText.copy(_:)), "c", to: edit)
        add("Paste", #selector(NSText.paste(_:)), "v", to: edit)
        add("Select All", #selector(NSText.selectAll(_:)), "a", to: edit)
        add("Check Access", #selector(checkAccess), "r", to: submenu("View"), owner: self)
        let setup = submenu("Setup")
        add("Save Selections", #selector(saveSelections), "s", to: setup, owner: self)
        add("Start or Restart Service", #selector(startService), "", to: setup, owner: self)
        setup.addItem(.separator())
        add("Request Reminders Access…", #selector(requestReminders), "", to: setup, owner: self)
        add("Open Reminders Settings…", #selector(openRemindersSettings), "", to: setup, owner: self)
        add("Open Full Disk Access Settings…", #selector(openFullDiskAccess), "", to: setup, owner: self)
        add("Show AMCP in Finder", #selector(revealApplication), "", to: setup, owner: self)
        add("Copy Daemon Path", #selector(copyDaemonPath), "", to: setup, owner: self)
        let windows = submenu("Window")
        NSApp.windowsMenu = windows
        add("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", to: windows)
        add("Zoom", #selector(NSWindow.performZoom(_:)), "", to: windows)
        windows.addItem(.separator())
        add("AMCP Settings", #selector(showWindow), "", to: windows, owner: self)
        let help = submenu("Help")
        add("AMCP Setup Help", #selector(showHelp), "?", to: help, owner: self)
        NSApp.helpMenu = help
        NSApp.mainMenu = menu
    }
}
