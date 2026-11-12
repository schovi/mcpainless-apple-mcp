import Foundation
import Testing
import AMCPCore
import AMCPIPC
import AMCPOnboarding

private func accessStatus(_ status: String = "off") -> JSON {
    .object(["domains": .object(Dictionary(uniqueKeysWithValues: [Domain.reminders, .notes, .messages].map {
        ($0.rawValue, .object(["status": .string(status)]))
    }))])
}

@Test @MainActor func setupDoesNotRequestPermissionsOnLoadSaveOrCheck() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var requests = 0
    let paths = DataPaths(root: directory)
    let model = try SetupModel(paths: paths, applicationURL: directory.appendingPathComponent("AMCP.app"), checkStatus: { accessStatus() }, requestRemindersAccess: { requests += 1; return true })
    #expect(requests == 0)
    for domain in [Domain.reminders, .notes, .messages] { model.setExposed(domain, false) }
    #expect(model.hasUnsavedChanges)
    #expect(model.status(for: .messages) == "Save to apply")
    #expect(!model.canRequestReminders)
    #expect(!model.canOpenFullDiskAccess)
    await model.save()
    await model.checkAccess()
    await model.requestReminders()
    #expect(requests == 0)
    #expect(!model.hasUnsavedChanges)
    #expect(try Policy.load(from: paths.policy).reminders == .off)
    #expect(try Policy.load(from: paths.policy).notes == .off)
    #expect(model.status(for: .messages) == "Not exposed")
}

@Test @MainActor func setupRequestsRemindersOnlyAfterExplicitSavedSelection() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory)
    var policy = Policy()
    try policy.set(.reminders, .off)
    try policy.save(to: paths.policy)
    var requests = 0
    let model = try SetupModel(paths: paths, applicationURL: directory.appendingPathComponent("AMCP.app"), checkStatus: { accessStatus("missing permission") }, requestRemindersAccess: { requests += 1; return false })
    model.setExposed(.reminders, true)
    await model.requestReminders()
    #expect(requests == 0)
    await model.save()
    #expect(model.canRequestReminders)
    await model.requestReminders()
    #expect(requests == 1)
    #expect(model.message.contains("not granted"))
    #expect(model.selection.reminders == .read)
    try policy.set(.reminders, .off)
    try policy.save(to: paths.policy)
    await model.requestReminders()
    #expect(requests == 1)
    #expect(model.error?.contains("disabled") == true)
}

@Test @MainActor func setupReenablingRemindersDoesNotRestoreWriteMode() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let paths = DataPaths(root: directory)
    var policy = Policy()
    try policy.set(.reminders, .write)
    try policy.save(to: paths.policy)
    let model = try SetupModel(paths: paths, applicationURL: directory.appendingPathComponent("AMCP.app"), checkStatus: { accessStatus() })
    #expect(model.selection.reminders == .write)
    model.setExposed(.reminders, false)
    model.setExposed(.reminders, true)
    #expect(model.selection.reminders == .read)
}

@Test @MainActor func setupServiceNeedsSavedSelectionsAndNeverRequestsAccess() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    actor Starts {
        var count = 0
        func increment() { count += 1 }
    }
    let starts = Starts()
    var requests = 0
    let model = try SetupModel(paths: DataPaths(root: directory), applicationURL: directory.appendingPathComponent("AMCP.app"), checkStatus: { accessStatus() }, requestRemindersAccess: { requests += 1; return true }, startBackgroundService: { await starts.increment() })
    model.setExposed(.notes, false)
    await model.startService()
    #expect(await starts.count == 0)
    await model.save()
    await model.startService()
    #expect(await starts.count == 1)
    #expect(requests == 0)
}

@Test @MainActor func setupStartsAStoppedServiceAndReportsReadyOnlyWithIt() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    actor Service {
        var running = false, starts = 0
        func start() { running = true; starts += 1 }
    }
    let service = Service()
    let model = try SetupModel(paths: DataPaths(root: directory), applicationURL: directory.appendingPathComponent("AMCP.app"), checkStatus: {
        guard case .object(var status) = accessStatus("ok") else { return .null }
        status["background_service_running"] = .bool(await service.running)
        return .object(status)
    }, startBackgroundService: { await service.start() })
    await model.checkAccess()
    // Granted permissions without the service are not usable by any client.
    #expect(model.status(for: .notes) == "Service not running")
    await model.startServiceIfStopped()
    #expect(await service.starts == 1)
    #expect(model.status(for: .notes) == "Ready")
    await model.startServiceIfStopped()
    #expect(await service.starts == 1)
}
