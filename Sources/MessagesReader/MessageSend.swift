import Foundation
import AMCPCore

/// Read-only support for `messages_send`: whom a send reaches, and whether Messages recorded it.
extension MessagesReader {
    public func sendSupport(_ stage: JSON, arguments: Arguments) throws -> JSON {
        guard case .object(let details) = stage else { throw AMCPError.invalid("Invalid send stage") }
        switch details["stage"]?.string {
        case "resolve": return try sendTarget(arguments)
        case "receipt":
            guard let baseline = details["baseline"]?.integer, let mode = details["mode"]?.string, let target = details["target"]?.string else {
                throw AMCPError.invalid("Invalid send receipt request")
            }
            return try sendReceipt(text: try arguments.requiredString("text"), baseline: baseline, mode: mode, target: target)
        default: throw AMCPError.invalid("Invalid send stage")
        }
    }

    /// Accepts a phone number or an email address, nothing else that Messages could interpret.
    static func normalizedRecipient(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.contains("@") {
            guard trimmed.utf8.count <= 254, !trimmed.contains(where: \.isWhitespace) else { throw AMCPError.invalid("to must be a phone number or an email address") }
            return trimmed
        }
        let number = trimmed.filter { !" -().".contains($0) }
        let digits = number.hasPrefix("+") ? number.dropFirst() : Substring(number)
        guard (3...15).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw AMCPError.invalid("to must be a phone number or an email address")
        }
        return number
    }

    func sendTarget(_ arguments: Arguments) throws -> JSON {
        let chatID = arguments["chat_id"]?.string, recipient = arguments["to"]?.string
        guard (chatID == nil) != (recipient == nil) else { throw AMCPError.invalid("Provide exactly one of chat_id or to") }
        guard !(try arguments.requiredString("text")).contains("\0") else { throw AMCPError.invalid("text contains an unsupported character") }
        let requested = arguments["service"]?.string
        guard requested == nil || requested == "iMessage" || requested == "SMS" else { throw AMCPError.invalid("service must be iMessage or SMS") }
        let database = try open()
        // Rows above this id that match the text are the receipt for this send.
        let baseline = try database.query("SELECT COALESCE(MAX(ROWID), 0) AS value FROM message").first?["value"]?.json ?? .number(0)
        if let recipient {
            let handle = try Self.normalizedRecipient(recipient)
            return .object(["baseline": baseline, "mode": .string("participant"), "target": .string(handle), "service": .string(requested ?? "iMessage"),
                            "name": .null, "participants": .array([.string(handle)])])
        }
        let serviceColumn = try database.columns("chat").contains("service_name") ? ", service_name AS service" : ""
        guard let row = try database.query("SELECT ROWID AS row_id, display_name AS name\(serviceColumn) FROM chat WHERE guid = ?", [.text(chatID!)]).first,
              case .integer(let chat) = row["row_id"] else { throw AMCPError.unavailable("Chat not found; list chats with messages_chats") }
        let handles = try database.query("SELECT h.id AS handle FROM chat_handle_join j JOIN handle h ON h.ROWID = j.handle_id WHERE j.chat_id = ? ORDER BY h.ROWID", [.integer(chat)])
            .compactMap { $0["handle"]?.string }
        guard !handles.isEmpty else { throw AMCPError.unavailable("Chat has no participants to send to") }
        let stored = row["service"]?.string
        let service = requested ?? (stored == nil || stored == "iMessage" ? "iMessage" : "SMS")
        // A one-person chat is addressed by its handle: on macOS 26 a send to such a chat id can report success and deliver nothing.
        let direct = handles.count == 1
        return .object(["baseline": baseline, "mode": .string(direct ? "participant" : "chat"), "target": .string(direct ? handles[0] : chatID!),
                        "service": .string(service), "name": row["name"]?.string.flatMap { $0.isEmpty ? nil : JSON.string($0) } ?? .null,
                        "participants": .array(handles.map(JSON.string))])
    }

    func sendReceipt(text: String, baseline: Int, mode: String, target: String) throws -> JSON {
        let database = try open()
        let available = try database.columns("message")
        let optional = ["error", "is_sent", "is_delivered", "service"].filter(available.contains)
        let rows = try database.query("""
            SELECT m.guid AS id, m.text, m.attributedBody, c.guid AS chat_id, c.chat_identifier AS identifier, h.id AS handle\(optional.map { ", m.\($0)" }.joined())
            FROM message m LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
            LEFT JOIN chat c ON c.ROWID = j.chat_id LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.ROWID > ? AND m.is_from_me = 1 ORDER BY m.ROWID DESC LIMIT 100
            """, [.integer(Int64(baseline))])
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines), key = ContactIndex.key(target)
        for row in rows {
            let plain = row["text"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            let body = plain ?? row["attributedBody"]?.data.flatMap { try? AttributedBodyDecoder.decode($0) }
            guard body?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted else { continue }
            let chat = row["chat_id"]?.string
            if mode == "chat" { guard chat == nil || chat == target else { continue } }
            else {
                let handles = [row["handle"]?.string, row["identifier"]?.string].compactMap { $0 }
                guard handles.isEmpty || handles.contains(where: { ContactIndex.key($0) == key }) else { continue }
            }
            var result: [String: JSON] = ["found": .bool(true), "message_id": row["id"]?.json ?? .null, "chat_id": chat.map(JSON.string) ?? .null]
            if let service = row["service"]?.string { result["service"] = .string(service) }
            func flag(_ name: String) -> Bool { if case .integer(let value) = row[name] { value != 0 } else { false } }
            if chat == nil {
                result["status"] = .string("failed")
                result["note"] = .string("Messages recorded the message without a conversation, so it was not delivered.")
            } else if flag("error") { result["status"] = .string("failed"); result["note"] = .string("Messages reported a delivery error.") }
            else if flag("is_delivered") { result["status"] = .string("delivered") }
            else if !available.contains("is_sent") || flag("is_sent") { result["status"] = .string("sent") }
            else { result["status"] = .string("pending") }
            return .object(result)
        }
        return .object(["found": .bool(false)])
    }
}
