import SwiftUI
import AMCPCore

struct SetupView: View {
    @ObservedObject var model: SetupModel
    var quit: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Choose what AMCP can expose").font(.title2).fontWeight(.semibold)
                Text("Every app is optional. Your selections control the tools your MCP client can use.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            Form {
                // One card per app: its switch, its options and its macOS permission stay together.
                Section {
                    exposureRow(.reminders, title: "Reminders", detail: "Lists and reminders.")
                    if model.selection.reminders != .off {
                        Toggle("Allow changes to Reminders", isOn: Binding(
                            get: { model.selection.reminders == .write },
                            set: { model.selection.reminders = $0 ? .write : .read }
                        ))
                        .help("Enables create, update and complete tools")
                        permissionRow("macOS permission", detail: "macOS grants read and write access. AMCP still follows the switch above.",
                                      granted: model.status(for: .reminders) == "Ready", enabled: model.canRequest(.reminders),
                                      request: { await model.requestReminders() }, settings: .reminders)
                    }
                }
                Section {
                    exposureRow(.calendar, title: "Calendar", detail: "Calendars and events.")
                    if model.selection.calendar != .off {
                        Toggle("Allow adding events", isOn: Binding(
                            get: { model.selection.calendar == .write },
                            set: { model.selection.calendar = $0 ? .write : .read }
                        ))
                        .help("Enables the create tool. It cannot change or delete events, or invite people.")
                        permissionRow("macOS permission", detail: "macOS grants read and write access. AMCP still follows the switch above.",
                                      granted: model.status(for: .calendar) == "Ready", enabled: model.canRequest(.calendar),
                                      request: { await model.requestCalendar() }, settings: .calendar)
                    }
                }
                Section {
                    exposureRow(.notes, title: "Notes", detail: "Read only. Uses a temporary database copy.")
                    if model.selection.notes != .off { fullDiskAccessRow(.notes, sharedWith: "Messages") }
                }
                Section {
                    exposureRow(.messages, title: "Messages", detail: "Reads chats.")
                    if model.selection.messages != .off {
                        Toggle("Allow sending messages", isOn: Binding(
                            get: { model.selection.messages == .write },
                            set: { model.selection.messages = $0 ? .write : .read }
                        ))
                        .help("Enables the send tool. The switch below controls the confirmation dialog.")
                        fullDiskAccessRow(.messages, sharedWith: "Notes")
                        if model.selection.messages == .write {
                            Toggle(isOn: $model.selection.confirmSend) {
                                Text("Ask before every message")
                                Text(model.selection.confirmSend ? "A dialog shows the recipient and the text. Nothing is sent until you click Send."
                                     : "A message leaves as soon as the MCP client sends it. Nobody sees it first. Use this only on a Mac with no person at the screen.")
                                    .font(.callout).foregroundStyle(model.selection.confirmSend ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                            }
                            permissionRow("Control of Messages", detail: model.selection.confirmSend ? "macOS asks once. AMCP still asks you before every message." : "macOS asks once.",
                                          granted: false, enabled: model.canRequestMessagesControl,
                                          request: { await model.requestMessagesAccess() }, settings: .automation)
                        }
                    }
                }
                Section {
                    exposureRow(.contacts, title: "Contacts", detail: "Read only. Names message senders and finds chats and contacts by name.")
                    if model.selection.contacts != .off {
                        permissionRow("macOS permission", detail: "macOS grants read and write access. AMCP only reads contacts.",
                                      granted: model.status(for: .contacts) == "Ready", enabled: model.canRequest(.contacts),
                                      request: { await model.requestContacts() }, settings: .contacts)
                    }
                }
                Section("Connect a client") {
                    Text("An MCP client reaches your apps through AMCP. Restart the client after you add it.").font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Copy Claude Code Command") { model.copyClaudeCodeCommand() }
                        Button("Copy JSON Configuration") { model.copyClientConfiguration() }
                            .help("For Claude Desktop, Cursor and other clients with an mcpServers file")
                    }
                }
                Section("General") {
                    Toggle(isOn: Binding(get: { model.settings.startAtLogin }, set: { value in Task { await model.setStartAtLogin(value) } })) {
                        Text("Start at login")
                        Text("The service starts when you log in. Off: it starts when you open AMCP.").font(.callout).foregroundStyle(.secondary)
                    }
                    Toggle(isOn: Binding(get: { model.settings.showInMenuBar }, set: { model.setShowInMenuBar($0) })) {
                        Text("Show in menu bar")
                        Text("AMCP has no Dock icon. Without the menu bar item, open AMCP from Applications to see this window.").font(.callout).foregroundStyle(.secondary)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Quit AMCP")
                            Text("Stops the service too. MCP clients have no access until you open AMCP again.").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Quit AMCP") { quit() }.fixedSize()
                    }
                }
                Section("Background service") {
                    Label(model.serviceRunning ? "Background service running" : "Background service not checked or not running", systemImage: model.serviceRunning ? "checkmark.circle" : "info.circle")
                    Text("The service gives MCP clients this app’s permissions. It starts when you open AMCP.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Start or Restart Service") { Task { await model.startService() } }
                            .disabled(model.hasUnsavedChanges)
                        Button("Check Access") { Task { await model.checkAccess() } }
                            .keyboardShortcut("r", modifiers: .command)
                            .disabled(model.hasUnsavedChanges)
                    }
                    Text("Closing this window keeps the service running. MCP sessions survive a restart.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(model.busy)
            Divider()
            HStack(spacing: 12) {
                if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking setup") }
                Text(model.hasUnsavedChanges ? "Unsaved selections. Save to enable the access buttons." : model.message)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(model.hasUnsavedChanges ? "Unsaved selections" : model.message)
                Button("Save Selections") { Task { await model.save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
            .padding(16)
        }
        .frame(minWidth: 620, minHeight: 680)
        .alert("AMCP could not complete setup.", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) { Button("OK", role: .cancel) { model.error = nil } }
        message: { Text(model.error ?? "") }
    }
    private func exposureRow(_ domain: Domain, title: String, detail: String) -> some View {
        let status = model.status(for: domain)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(title, isOn: Binding(
                    get: { model.selection.mode(for: domain) != .off },
                    set: { model.setExposed(domain, $0) }
                )).toggleStyle(.checkbox).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Label(status, systemImage: status == "Ready" ? "checkmark.circle.fill" : "info.circle")
                .font(.callout).foregroundStyle(status == "Ready" ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                .accessibilityElement(children: .combine)
        }
    }
    private func permissionRow(_ title: String, detail: String, granted: Bool, enabled: Bool, request: @escaping () async -> Void, settings: PrivacyPane) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted { grantedLabel } else {
                Button("Request Access…") { Task { await request() } }.disabled(!enabled).fixedSize()
            }
            Button("Open Settings…") { model.openSettings(settings) }.disabled(!enabled).fixedSize()
        }
    }
    private func fullDiskAccessRow(_ domain: Domain, sharedWith other: String) -> some View {
        let granted = model.status(for: domain) == "Ready"
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Full Disk Access")
                    Text("One permission, shared with \(other). Add AMCP.app in Privacy & Security → Full Disk Access and turn it on.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if granted { grantedLabel }
                Button("Open Settings…") { model.openSettings(.fullDiskAccess) }.disabled(!model.canOpenFullDiskAccess).fixedSize()
            }
            if !granted {
                HStack {
                    // The real file icon: a plain square symbol reads as an empty checkbox.
                    Label { Text("AMCP.app") } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: model.applicationURL.path)).resizable().frame(width: 18, height: 18)
                    }
                        .draggable(model.applicationURL)
                        .help("Drag AMCP.app into the Full Disk Access list")
                    Text("Drag it into the list, or").font(.callout).foregroundStyle(.secondary)
                    Button("Show AMCP in Finder") { model.revealApplication() }
                }
            }
        }
    }
    private var grantedLabel: some View {
        Label("Granted", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
    }
}
