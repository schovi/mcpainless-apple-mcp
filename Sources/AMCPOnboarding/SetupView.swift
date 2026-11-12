import SwiftUI
import AMCPCore

struct SetupView: View {
    @ObservedObject var model: SetupModel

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
                Section("Apps") {
                    exposureRow(.reminders, title: "Reminders", detail: "Lists and reminders. Changes stay off unless you enable them below.")
                    Toggle("Allow changes to Reminders", isOn: Binding(
                        get: { model.selection.reminders == .write },
                        set: { model.selection.reminders = $0 ? .write : .read }
                    ))
                    .disabled(model.selection.reminders == .off)
                    .help("Enables create, update and complete tools")
                    exposureRow(.notes, title: "Notes", detail: "Read only. Uses a temporary database copy.")
                    exposureRow(.messages, title: "Messages", detail: "Reads chats. Sending stays off unless you enable it below.")
                    Toggle("Allow sending messages", isOn: Binding(
                        get: { model.selection.messages == .write },
                        set: { model.selection.messages = $0 ? .write : .read }
                    ))
                    .disabled(model.selection.messages == .off)
                    .help("AMCP shows every message in a dialog. Nothing is sent until you click Send.")
                    exposureRow(.contacts, title: "Contacts", detail: "Read only. Names message senders and finds chats and contacts by name.")
                }
                Section("macOS access") {
                    if model.hasUnsavedChanges {
                        Label("Save your selections before granting access.", systemImage: "info.circle")
                    }
                    if model.selection.reminders != .off {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Reminders")
                                Text("macOS grants read and write access. AMCP still follows your write switch.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Request Access…") { Task { await model.requestReminders() } }
                                .disabled(!model.canRequestReminders)
                        }
                        Button("Open Reminders Settings…") { model.openSettings(.reminders) }
                            .disabled(!model.canRequestReminders)
                    } else {
                        Label("Reminders access is not needed for your selections.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    if model.selection.contacts != .off {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Contacts")
                                Text("macOS grants read and write access. AMCP only reads contacts.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Request Access…") { Task { await model.requestContacts() } }
                                .disabled(!model.canRequestContacts)
                        }
                        Button("Open Contacts Settings…") { model.openSettings(.contacts) }
                            .disabled(!model.canRequestContacts)
                    } else {
                        Label("Contacts access is not needed for your selections.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    if model.selection.messages == .write {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Sending messages")
                                Text("macOS asks once to let AMCP control Messages. AMCP still asks you before every message.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Request Access…") { Task { await model.requestMessagesAccess() } }
                                .disabled(!model.canRequestMessagesControl)
                        }
                        Button("Open Automation Settings…") { model.openSettings(.automation) }
                            .disabled(!model.canRequestMessagesControl)
                    }
                    if model.needsFullDiskAccess {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Notes and Messages share Full Disk Access.")
                            Text("Open Privacy & Security → Full Disk Access, then add AMCP.app. AMCP cannot grant this permission for you.")
                                .font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Button("Open Full Disk Access Settings…") { model.openSettings(.fullDiskAccess) }
                                    .disabled(!model.canOpenFullDiskAccess)
                                Button("Show AMCP in Finder") { model.revealApplication() }
                            }
                            HStack {
                                Label("AMCP.app", systemImage: "app")
                                    .draggable(model.applicationURL)
                                    .help("Drag AMCP.app into Full Disk Access")
                                Spacer()
                                Button("Copy Daemon Path") { model.copyDaemonPath() }
                                    .help("For settings that require the executable")
                            }
                        }
                    } else {
                        Label("Full Disk Access is not needed for your selections.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Background service") {
                    Label(model.serviceRunning ? "Background service running" : "Background service not checked or not running", systemImage: model.serviceRunning ? "checkmark.circle" : "info.circle")
                    Text("Start the service so MCP uses this app’s permissions. Restart it after changing macOS permissions.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("Start or Restart Service") { Task { await model.startService() } }
                            .disabled(model.hasUnsavedChanges)
                        Button("Check Access") { Task { await model.checkAccess() } }
                            .keyboardShortcut("r", modifiers: .command)
                            .disabled(model.hasUnsavedChanges)
                    }
                    Text("Restarting disconnects MCP sessions. Closing or quitting setup keeps the service running.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(model.busy)
            Divider()
            HStack(spacing: 12) {
                if model.busy { ProgressView().controlSize(.small).accessibilityLabel("Checking setup") }
                Text(model.hasUnsavedChanges ? "Unsaved selections" : model.message)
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
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(title, isOn: Binding(
                    get: { model.selection.mode(for: domain) != .off },
                    set: { model.setExposed(domain, $0) }
                )).toggleStyle(.checkbox)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Label(model.status(for: domain), systemImage: model.status(for: domain) == "Ready" ? "checkmark.circle" : "info.circle")
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
        }
    }
}
