import Foundation
import os
import AMCPCore
import RemindersBackend
import MessagesReader
import NotesReader
import ContactsBackend

public actor Application {
    public let paths: DataPaths
    private let audit: AuditLog
    private let bridge: BackendBridge?
    private let reminders: RemindersBackend
    private let sender: MessageSender?
    /// Without `messageSender`, sending uses the bundled confirmation dialog next to the helpers. In-process mode has no sender.
    public init(paths: DataPaths = DataPaths(), helperDirectory: URL? = nil, helperDeadline: TimeInterval = 30, messageSender: MessageSender? = nil) async {
        bridge = helperDirectory.map { BackendBridge(directory: $0, paths: paths, deadline: helperDeadline) }
        sender = messageSender ?? helperDirectory.map { .system(confirmExecutable: $0.appendingPathComponent("amcpd")) }
        self.paths = paths
        audit = AuditLog(url: paths.audit)
        reminders = await RemindersBackend()
    }
    public func routes() throws -> [Route] {
        let policy = try Policy.load(from: paths.policy)
        var available = Router.routes.filter { policy.allows($0) && ($0.tool != "messages_send" || sender != nil) }
        for domain in [Domain.notes, .messages] where policy.mode(for: domain) != .off {
            do {
                switch domain {
                case .notes: try check(.notes)
                case .messages: try check(.messages)
                default: break
                }
            } catch AMCPError.unsupported {
                available.removeAll { $0.domain == domain }
            } catch {
                // Missing permission must remain discoverable; calls still fail before reading content.
            }
        }
        return available
    }
    public func call(_ tool: String, arguments: Arguments) async throws -> JSON {
        // Audit admission before reading private data; a broken audit log fails closed.
        let knownTool = Router.routes.contains { $0.tool == tool } ? tool : "unknown"
        try await audit.append(AuditEvent(tool: knownTool, backend: "policy", result: "requested"))
        var backend = "policy"
        do {
            let policy = try Policy.load(from: paths.policy)
            let route = try Router.route(tool, policy: policy)
            backend = route.backend
            try route.validate(arguments)
            var index: ContactIndex?
            let contact = arguments["contact"]?.string
            if route.domain == .messages, policy.contacts != .off {
                do { index = try await contactIndex { index in contact.map { !index.keys(matchingName: $0).isEmpty } ?? true } }
                catch { if contact != nil { throw error } } // Names are optional; a contact filter is not.
            }
            var contactKeys: [String]?
            if let contact {
                guard let index else { throw AMCPError.denied("contact filter requires Contacts in policy") }
                contactKeys = index.keys(matchingName: contact).sorted()
            }
            var result: JSON
            if tool == "messages_send" { result = try await send(arguments, index: index, confirm: policy.confirmSend) }
            else if route.domain == .contacts {
                let query = try arguments.requiredString("query"), limit = try arguments.limit()
                result = .array(try await contactIndex { !$0.search(query, limit: 1).isEmpty }.search(query, limit: limit).map(\.json))
            }
            else if let bridge, route.domain != .system {
                result = try bridge.call(BackendRequest(tool: tool, arguments: arguments, contactKeys: contactKeys), domain: route.domain)
            } else { switch route.domain {
            case .system: result = try tool == "amcp_status" ? doctor() : capabilities()
            case .reminders: result = try await reminders.call(tool, arguments: arguments)
            case .notes: result = try NotesReader(source: paths.notes).call(tool, arguments: arguments)
            case .messages: result = try MessagesReader(source: paths.messages).call(tool, arguments: arguments, contactKeys: contactKeys.map(Set.init))
            case .contacts: result = .null // Served above from the shared index.
            }
            }
            if let index { result = Self.addingContactNames(result, index: index) }
            try await audit.append(AuditEvent(tool: knownTool, backend: backend, result: "ok"))
            return .object(["backend": .string(backend), "untrusted_content": .bool(route.domain != .system), "data": result])
        } catch {
            try await audit.append(AuditEvent(tool: knownTool, backend: backend, result: "error"))
            throw error
        }
    }
    public func capabilities() throws -> JSON {
        .object([
            "tools": .array(try routes().map { .object(["name": .string($0.tool), "backend": .string($0.backend), "write": .bool($0.writes)]) }),
            "transport": .string(bridge == nil ? "stdio, in-process" : "Unix socket, subprocess helpers"),
            "write_support": .array(Router.routes.filter(\.writes).map { .string($0.tool) }),
            "notes_format": .string("lossy plain text Markdown; title and decoded body search"),
            "messages_decoder": .string("leading NSString in little-endian typedstream v4"),
            "schema_status": try doctor(),
        ])
    }
    public func doctor() throws -> JSON {
        let policy = try Policy.load(from: paths.policy)
        let checked = [Domain.reminders, .notes, .messages, .contacts]
        let statuses = OSAllocatedUnfairLock(initialState: [String](repeating: "off", count: checked.count))
        // Each check starts a helper process. Side by side, the slowest one sets the time instead of the sum.
        DispatchQueue.concurrentPerform(iterations: checked.count) { index in
            guard policy.mode(for: checked[index]) != .off else { return }
            let status = status(of: checked[index])
            statuses.withLock { $0[index] = status }
        }
        var domains: [String: JSON] = [:]
        for (domain, status) in zip(checked, statuses.withLock { $0 }) {
            var details: [String: JSON] = ["mode": .string(policy.mode(for: domain).rawValue), "status": .string(status)]
            if domain == .messages, policy.messages == .write { details["send_confirmation"] = .bool(policy.confirmSend) }
            domains[domain.rawValue] = .object(details)
        }
        return .object(["executor": .string(ProcessInfo.processInfo.processName), "domains": .object(domains), "permission_prompts": .bool(false), "architecture": .string(bridge == nil ? "in-process; TCC attribution unverified" : "subprocess helpers; responsible TCC identity depends on launcher")])
    }

    private nonisolated func status(of domain: Domain) -> String {
        do {
            switch domain {
            case .reminders: return try bridge?.call(BackendRequest(tool: "reminders_lists", checkOnly: true), domain: .reminders).string ?? RemindersBackend.authorization()
            case .contacts: return try bridge?.call(BackendRequest(tool: "contacts_search", checkOnly: true), domain: .contacts).string ?? ContactsBackend.authorization(file: paths.contacts)
            default: try check(domain); return "ok"
            }
        } catch let error as AMCPError { return error.localizedDescription }
        catch { return "Database missing or inaccessible; check Full Disk Access and file location" }
    }

    /// Resolve, confirm, send, then report only what Messages recorded. An uncertain send is never repeated.
    private func send(_ arguments: Arguments, index: ContactIndex?, confirm: Bool) async throws -> JSON {
        guard let sender else { throw AMCPError.unavailable("Sending needs the AMCP background service; open AMCP.app") }
        let bridge = self.bridge, source = paths.messages
        let reader: @Sendable (JSON) throws -> JSON = { stage in
            if let bridge { return try bridge.call(BackendRequest(tool: "messages_send", arguments: arguments, send: stage), domain: .messages) }
            return try MessagesReader(source: source).sendSupport(stage, arguments: arguments)
        }
        guard case .object(let target) = try reader(.object(["stage": .string("resolve")])), let baseline = target["baseline"],
              let mode = target["mode"]?.string, let address = target["target"]?.string, let service = target["service"]?.string,
              case .array(let handles) = target["participants"] else { throw AMCPError.unavailable("Cannot resolve the recipient") }
        let text = try arguments.requiredString("text")
        let people = handles.compactMap(\.string).map { handle in index?.name(for: handle).map { "\($0) (\(handle))" } ?? handle }.joined(separator: ", ")
        let preview = SendPreview(title: target["name"]?.string ?? people, detail: "\(people) · \(mode == "chat" ? "group conversation" : service)", text: text)
        // The dialog can stay open for most of a minute; keep that wait off the actor and the cooperative pool.
        let confirmed = try await !confirm ? true : withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, any Error>) in
            DispatchQueue.global().async { continuation.resume(with: Result { try sender.confirm(preview) }) }
        }
        try await audit.append(AuditEvent(tool: "messages_send", backend: "applescript", result: !confirm ? "unconfirmed" : confirmed ? "confirmed" : "declined"))
        guard confirmed else {
            throw AMCPError.denied("The person at the Mac did not confirm this message. Nothing was sent. Do not send it again unless they ask.")
        }
        var rejection: String?
        do { try sender.send(mode, address, service, text) }
        catch AMCPError.unavailable(let message) { rejection = message }
        // A rejected request still gets a short check: a message that left anyway must not be reported as unsent.
        let deadline = Date().addingTimeInterval(rejection == nil ? sender.receiptDeadline : min(2, sender.receiptDeadline))
        let stage = JSON.object(["stage": .string("receipt"), "baseline": baseline, "mode": .string(mode), "target": .string(address)])
        var receipt: [String: JSON]?
        while true {
            if case .object(let found)? = try? reader(stage), found["found"] == .bool(true) {
                receipt = found
                if found["status"] != .string("pending") { break }
            }
            guard Date() < deadline else { break }
            try await Task.sleep(for: .milliseconds(400))
        }
        if var receipt { receipt["found"] = nil; return .object(receipt) }
        if let rejection { throw AMCPError.unavailable("\(rejection) Messages recorded no outgoing message, so nothing was sent.") }
        return .object(["status": .string("outcome_unknown"), "note": .string("Messages accepted the request but recorded no outgoing message yet. It may still send. Ask the person to check the Messages app. Do not send again.")])
    }

    /// The cached index can lack a contact added since it was loaded. When `found` fails on it, Contacts is read again before "not found" is reported.
    private func contactIndex(found: (ContactIndex) -> Bool = { _ in true }) async throws -> ContactIndex {
        let bridge = self.bridge, file = paths.contacts, key = "\(paths.root.path)|\(file?.path ?? "system")|\(bridge == nil)"
        let load: @Sendable () throws -> ContactIndex = {
            if let bridge { return try ContactIndex(json: bridge.call(BackendRequest(tool: "contacts_search", exportContacts: true), domain: .contacts)) }
            return ContactIndex(try ContactsBackend.records(file: file))
        }
        let index = try await ContactCache.shared.index(key: key, load: load)
        return found(index) ? index : try await ContactCache.shared.index(key: key, maximumAge: ContactCache.shared.lifetime, load: load)
    }
    /// Loads contact names before the first request needs them.
    public func warmContacts() async {
        if (try? Policy.load(from: paths.policy))?.contacts != .off { _ = try? await contactIndex() }
    }
    /// Adds names to `messages_chats` participants and to incoming message senders.
    static func addingContactNames(_ value: JSON, index: ContactIndex) -> JSON {
        func named(_ items: [JSON], handleKey: String, nameKey: String, include: ([String: JSON]) -> Bool) -> JSON {
            .array(items.map { item in
                guard case .object(var object) = item, include(object), let handle = object[handleKey]?.string,
                      let name = index.name(for: handle) else { return item }
                object[nameKey] = .string(name)
                return .object(object)
            })
        }
        switch value {
        case .array(let chats):
            return .array(chats.map { chat in
                guard case .object(var object) = chat, case .array(let participants) = object["participants"] else { return chat }
                object["participants"] = named(participants, handleKey: "handle", nameKey: "name") { _ in true }
                return .object(object)
            })
        case .object(var root):
            guard case .array(let messages) = root["messages"] else { return value }
            // Outgoing rows carry the recipient's handle, so they get no sender name.
            root["messages"] = named(messages, handleKey: "sender", nameKey: "sender_name") { $0["is_from_me"] == .number(0) }
            return .object(root)
        default: return value
        }
    }
    private nonisolated func check(_ domain: Domain) throws {
        if let bridge {
            _ = try bridge.call(BackendRequest(tool: domain == .notes ? "notes_folders" : "messages_chats", checkOnly: true), domain: domain)
        } else if domain == .notes { try NotesReader(source: paths.notes).check() }
        else { try MessagesReader(source: paths.messages).check() }
    }
    public func liveSmoke() async throws -> JSON {
        var output: [String: JSON] = [:]
        for tool in ["reminders_lists", "notes_folders", "messages_chats"] {
            do {
                let route = try Router.route(tool, policy: Policy.load(from: paths.policy))
                let count: JSON
                if let bridge {
                    try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "requested"))
                    do {
                        count = try bridge.call(BackendRequest(tool: tool, countOnly: true), domain: route.domain)
                        try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "ok"))
                    } catch {
                        try await audit.append(AuditEvent(tool: tool, backend: route.backend, result: "error"))
                        throw error
                    }
                } else {
                    let response = try await call(tool, arguments: [:])
                    guard case .object(let object) = response, let data = object["data"] else { throw AMCPError.unavailable("Invalid probe result") }
                    count = try HelperProtocol.count(data, tool: tool)
                }
                output[tool] = count
            } catch let error as AMCPError { output[tool] = .object(["status": .string(error.localizedDescription)]) }
            catch { output[tool] = .object(["status": .string("Access unavailable; check doctor")]) }
        }
        return .object(output)
    }
}
