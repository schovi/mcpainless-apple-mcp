import AppKit
import SwiftUI
import AMCPCore
import AMCPIPC

@MainActor
public enum SetupApplication {
    public static func run(paths: DataPaths, applicationURL: URL) {
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        let delegate: SetupDelegate
        do { delegate = try SetupDelegate(paths: paths, applicationURL: applicationURL) }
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
    /// An update replaced this app while its window was open. The old process fails every permission check, so the new app takes over.
    private nonisolated static func relaunchAfterUpdate(_ applicationURL: URL) {
        let executable = applicationURL.appendingPathComponent("Contents/MacOS/amcpd").path
        // The installer moves the new bundle into place a moment after it removes the old one.
        for _ in 0..<50 where !FileManager.default.isExecutableFile(atPath: executable) { Thread.sleep(forTimeInterval: 0.2) }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", applicationURL.path] + ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("AMCP_") }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        try? open.run()
        open.waitUntilExit()
        exit(0)
    }
}

@MainActor
private final class SetupDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let model: SetupModel
    private var window: NSWindow?

    init(paths: DataPaths, applicationURL: URL) throws {
        model = try SetupModel(paths: paths, applicationURL: applicationURL)
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 780), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "AMCP Setup"
        window.contentViewController = NSHostingController(rootView: SetupView(model: model))
        window.contentMinSize = NSSize(width: 620, height: 680)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("AMCPSetup")
        window.center()
        self.window = window
        buildMenu()
        showWindow()
        // Status checks never prompt for consent. A stopped service starts here, so no manual step is needed after an install.
        Task { await model.startServiceIfStopped() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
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
        case #selector(requestReminders), #selector(openRemindersSettings): model.canRequestReminders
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
        add("Quit AMCP", #selector(NSApplication.terminate(_:)), "q", to: app)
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
        add("AMCP Setup", #selector(showWindow), "", to: windows, owner: self)
        let help = submenu("Help")
        add("AMCP Setup Help", #selector(showHelp), "?", to: help, owner: self)
        NSApp.helpMenu = help
        NSApp.mainMenu = menu
    }
}
