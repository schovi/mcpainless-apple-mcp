import Foundation
import AppKit
import Combine
@preconcurrency import EventKit
@preconcurrency import Contacts
import AMCPCore
import AMCPIPC
import AMCPServer

public enum PrivacyPane: Sendable {
    case reminders, calendar, contacts, fullDiskAccess, automation
    public var url: URL {
        let anchor = switch self {
        case .reminders: "Privacy_Reminders"
        case .calendar: "Privacy_Calendars"
        case .contacts: "Privacy_Contacts"
        case .fullDiskAccess: "Privacy_AllFiles"
        case .automation: "Privacy_Automation"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

@MainActor
public final class SetupModel: ObservableObject {
    @Published public var selection: Policy
    @Published public private(set) var statuses: [Domain: String] = [:]
    @Published public private(set) var busy = false
    @Published public private(set) var serviceRunning = false
    @Published public private(set) var message = "Choose the apps you want to expose, then save your selections."
    @Published public var error: String?
    @Published public private(set) var settings: AppSettings
    public let applicationURL: URL
    private let paths: DataPaths
    private var savedPolicy: Policy
    private let checkStatus: @Sendable () async throws -> JSON
    private let requestRemindersAccess: @MainActor () async throws -> Bool
    private let requestCalendarAccess: @MainActor () async throws -> Bool
    private let requestContactsAccess: @MainActor () async throws -> Bool
    private let requestMessagesControl: @Sendable () throws -> Bool
    private let startBackgroundService: @Sendable () async throws -> Void
    private let stopBackgroundService: @Sendable () throws -> Void

    public init(
        paths: DataPaths,
        applicationURL: URL,
        checkStatus: (@Sendable () async throws -> JSON)? = nil,
        requestRemindersAccess: (@MainActor () async throws -> Bool)? = nil,
        requestCalendarAccess: (@MainActor () async throws -> Bool)? = nil,
        requestContactsAccess: (@MainActor () async throws -> Bool)? = nil,
        requestMessagesControl: (@Sendable () throws -> Bool)? = nil,
        startBackgroundService: (@Sendable () async throws -> Void)? = nil,
        stopBackgroundService: (@Sendable () throws -> Void)? = nil
    ) throws {
        // A damaged settings file falls back to the defaults; it holds no access decision.
        settings = (try? AppSettings.load(from: paths.settings)) ?? AppSettings()
        self.paths = paths
        self.applicationURL = applicationURL
        let policy = try Policy.load(from: paths.policy)
        selection = policy; savedPolicy = policy
        let directory = applicationURL.appendingPathComponent("Contents/MacOS")
        self.checkStatus = checkStatus ?? {
            let daemonStatus = try DaemonClient.call(tool: "amcp_status", socket: paths.socket)
            let status: JSON
            if let daemonStatus { status = daemonStatus }
            else { status = try await Application(paths: paths, helperDirectory: directory).doctor() }
            guard case .object(var details) = status else { throw AMCPError.unavailable("Invalid access status") }
            details["background_service_running"] = .bool(daemonStatus != nil)
            return .object(details)
        }
        // Without the usage text in Info.plist macOS ends the process instead of asking.
        func requireUsageText(_ key: String) throws {
            guard Bundle.main.object(forInfoDictionaryKey: key) is String else {
                throw AMCPError.unavailable("Open setup with amcp setup so macOS can find the permission description.")
            }
        }
        self.requestRemindersAccess = requestRemindersAccess ?? {
            try requireUsageText("NSRemindersFullAccessUsageDescription")
            return try await EKEventStore().requestFullAccessToReminders()
        }
        self.requestCalendarAccess = requestCalendarAccess ?? {
            try requireUsageText("NSCalendarsFullAccessUsageDescription")
            return try await EKEventStore().requestFullAccessToEvents()
        }
        self.requestContactsAccess = requestContactsAccess ?? {
            try requireUsageText("NSContactsUsageDescription")
            return try await CNContactStore().requestAccess(for: .contacts)
        }
        self.requestMessagesControl = requestMessagesControl ?? { try MessageSender.requestAutomation() }
        self.startBackgroundService = startBackgroundService ?? {
            let settings = (try? AppSettings.load(from: paths.settings)) ?? AppSettings()
            try AgentInstallation.replace(executable: directory.appendingPathComponent("amcpd"), paths: paths, startAtLogin: settings.startAtLogin)
        }
        self.stopBackgroundService = stopBackgroundService ?? { try AgentInstallation.stop() }
    }
    public var hasUnsavedChanges: Bool {
        selection.confirmSend != savedPolicy.confirmSend || Domain.apps.contains { selection.mode(for: $0) != savedPolicy.mode(for: $0) }
    }
    public var needsFullDiskAccess: Bool { selection.notes != .off || selection.messages != .off }
    public func canRequest(_ domain: Domain) -> Bool { !busy && !hasUnsavedChanges && savedPolicy.mode(for: domain) != .off }
    public var canRequestMessagesControl: Bool { !busy && !hasUnsavedChanges && savedPolicy.messages == .write }
    public var canOpenFullDiskAccess: Bool { !busy && !hasUnsavedChanges && needsFullDiskAccess }

    public func setExposed(_ domain: Domain, _ exposed: Bool) {
        guard !busy else { return }
        do { try selection.set(domain, exposed ? .read : .off) }
        catch { self.error = error.localizedDescription }
    }
    public func status(for domain: Domain) -> String {
        if selection.mode(for: domain) != savedPolicy.mode(for: domain) { return "Save to apply" }
        if selection.mode(for: domain) == .off { return "Not exposed" }
        switch statuses[domain] {
        // Clients reach Apple data only through the service; without it nothing is ready.
        case "ok": return serviceRunning ? "Ready" : "Service not running"
        case "missing permission": return "Access not granted"
        case "denied", "restricted": return "Access denied"
        case "off": return "Disabled in policy"
        case let value? where value.hasPrefix("Database missing"): return "Access unavailable"
        case let value? where value.hasPrefix("Unsupported schema"): return "Unsupported database format"
        case nil: return "Not checked"
        default: return statuses[domain]!
        }
    }
    public func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try selection.save(to: paths.policy)
            savedPolicy = selection
            message = "Selections saved. Grant access only for the apps you selected."
            try await refreshStatuses()
        } catch { self.error = error.localizedDescription }
    }
    public func checkAccess() async {
        guard !busy, !hasUnsavedChanges else { return }
        busy = true
        defer { busy = false }
        do { try await refreshStatuses(); message = "Access checked. Disabled apps need no permissions." }
        catch { self.error = error.localizedDescription }
    }
    public func requestReminders() async { await request(.reminders, name: "Reminders", requestRemindersAccess) }
    public func requestCalendar() async { await request(.calendar, name: "Calendar", requestCalendarAccess) }
    public func requestContacts() async { await request(.contacts, name: "Contacts", requestContactsAccess) }
    private func request(_ domain: Domain, name: String, _ ask: @MainActor () async throws -> Bool) async {
        guard canRequest(domain) else { return }
        busy = true
        defer { busy = false }
        do {
            // Reload before requesting a grant, so an external policy change still takes effect.
            guard try Policy.load(from: paths.policy).mode(for: domain) != .off else { throw AMCPError.denied("\(name) is disabled in policy") }
            let granted = try await ask()
            message = granted ? "\(name) access granted. Restart the service, then check access." : "\(name) access was not granted. You can change it in \(name) Settings."
            try await refreshStatuses()
        } catch { self.error = error.localizedDescription }
    }
    /// Triggers the macOS prompt that lets AMCP control Messages. It sends no message.
    public func requestMessagesAccess() async {
        guard canRequestMessagesControl else { return }
        busy = true
        defer { busy = false }
        do {
            guard try Policy.load(from: paths.policy).messages == .write else { throw AMCPError.denied("Sending messages is disabled in policy") }
            let request = requestMessagesControl
            let granted = try await Task.detached { try request() }.value
            message = granted ? "AMCP can control Messages.\(savedPolicy.confirmSend ? " Every message still needs your confirmation." : "")" : "Control of Messages was not allowed. You can change it in Automation Settings."
        } catch { self.error = error.localizedDescription }
    }
    public func startService() async {
        guard !busy, !hasUnsavedChanges else { return }
        busy = true
        defer { busy = false }
        do {
            let start = startBackgroundService
            try await Task.detached { try await start() }.value
            message = "Background service started with your saved selections."
            try await refreshStatuses()
        } catch { self.error = error.localizedDescription }
    }
    /// Re-registers the service, because "start at login" is where its registration lives.
    public func setStartAtLogin(_ enabled: Bool) async {
        guard !busy, settings.startAtLogin != enabled else { return }
        busy = true
        defer { busy = false }
        var updated = settings
        updated.startAtLogin = enabled
        do {
            try updated.save(to: paths.settings)
            settings = updated
            let start = startBackgroundService
            try await Task.detached { try await start() }.value
            message = enabled ? "AMCP starts when you log in." : "AMCP starts only when you open it."
            try await refreshStatuses()
        } catch { self.error = error.localizedDescription }
    }
    public func setShowInMenuBar(_ enabled: Bool) {
        var updated = settings
        updated.showInMenuBar = enabled
        do { try updated.save(to: paths.settings); settings = updated }
        catch { self.error = error.localizedDescription }
    }
    /// Stops the service for this login session. Opening AMCP starts it again.
    public func stopService() async {
        let stop = stopBackgroundService
        do { try await Task.detached { try stop() }.value; serviceRunning = false }
        catch { self.error = error.localizedDescription }
    }
    /// Called when the window opens: a stopped service is the usual reason that clients see no access.
    public func startServiceIfStopped() async {
        await checkAccess()
        if !serviceRunning, error == nil { await startService() }
    }
    public func openSettings(_ pane: PrivacyPane) {
        let allowed = switch pane {
        case .reminders: canRequest(.reminders)
        case .calendar: canRequest(.calendar)
        case .contacts: canRequest(.contacts)
        case .automation: canRequestMessagesControl
        case .fullDiskAccess: canOpenFullDiskAccess
        }
        guard allowed else { return }
        if !NSWorkspace.shared.open(pane.url), !NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app")) {
            error = "Open System Settings, then Privacy & Security."
        }
    }
    public func revealApplication() { NSWorkspace.shared.activateFileViewerSelecting([applicationURL]) }
    public func copyDaemonPath() {
        copy(applicationURL.appendingPathComponent("Contents/MacOS/amcpd").path, message: "Daemon path copied. Use it if macOS requires selecting the executable directly.")
    }
    var clientExecutable: String { applicationURL.appendingPathComponent("Contents/MacOS/amcp").path }
    /// The path is quoted, because the prepared app lives in "Application Support".
    public var claudeCodeCommand: String { "claude mcp add --scope user amcp -- '\(clientExecutable)' serve --stdio" }
    public var clientConfiguration: String {
        """
        {
          "mcpServers": {
            "amcp": { "command": "\(clientExecutable)", "args": ["serve", "--stdio"] }
          }
        }
        """
    }
    public func copyClaudeCodeCommand() { copy(claudeCodeCommand, message: "Command copied. Run it in Terminal.") }
    public func copyClientConfiguration() { copy(clientConfiguration, message: "Configuration copied. Merge it into your client's MCP configuration file.") }
    private func copy(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        self.message = message
    }
    private func refreshStatuses() async throws {
        let check = checkStatus
        let result = try await Task.detached { try await check() }.value
        guard case .object(let root) = result, case .object(let domains) = root["domains"] else {
            throw AMCPError.unavailable("Access check returned an invalid response")
        }
        serviceRunning = root["background_service_running"]?.boolean ?? false
        for domain in Domain.apps {
            if case .object(let details) = domains[domain.rawValue] { statuses[domain] = details["status"]?.string }
        }
    }
}
