import Foundation

public struct ContactRecord: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let phones: [String]
    public let emails: [String]
    public init(id: String, name: String, phones: [String], emails: [String]) {
        self.id = id; self.name = name; self.phones = phones; self.emails = emails
    }
    public var keys: Set<String> { Set((phones + emails).compactMap(ContactIndex.key)) }
}

public struct ContactIndex: Sendable {
    public let records: [ContactRecord]
    private let names: [String: String]

    public init(_ records: [ContactRecord]) {
        self.records = records
        var names: [String: String] = [:]
        var ambiguous: Set<String> = []
        for record in records where !record.name.isEmpty {
            for key in record.keys {
                if let existing = names[key], existing != record.name { ambiguous.insert(key) }
                else { names[key] = record.name }
            }
        }
        // A handle shared by different people gets no name rather than a guess.
        for key in ambiguous { names[key] = nil }
        self.names = names
    }

    /// Emails compare case-insensitively. Phones compare on their last 9 digits.
    /// shortcut: suffix matching ignores country codes, so two numbers that differ only in country code collide; parse E.164 if that shows up.
    public static func key(_ handle: String) -> String? {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("@") { return trimmed.lowercased() }
        let digits = trimmed.filter(\.isASCII).filter(\.isNumber)
        if digits.isEmpty { return nil }
        return digits.count >= 7 ? String(digits.suffix(9)) : digits
    }

    public func name(for handle: String) -> String? { Self.key(handle).flatMap { names[$0] } }

    public func keys(matchingName query: String) -> Set<String> {
        records.filter { $0.name.localizedCaseInsensitiveContains(query) }.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
    }

    /// Matches a name fragment, or a phone number or email in any format.
    public func search(_ query: String, limit: Int) -> [ContactRecord] {
        let key = Self.key(query)
        return Array(records.filter { record in
            record.name.localizedCaseInsensitiveContains(query) || key.map(record.keys.contains) == true
        }.prefix(limit))
    }

    public var json: JSON { .array(records.map(\.json)) }
    public init(json: JSON) throws {
        guard case .array(let rows) = json else { throw AMCPError.invalid("Invalid contacts export") }
        self.init(try rows.map(ContactRecord.init(json:)))
    }
}

public extension ContactRecord {
    var json: JSON {
        .object(["id": .string(id), "name": .string(name), "phones": .array(phones.map(JSON.string)), "emails": .array(emails.map(JSON.string))])
    }
    init(json: JSON) throws {
        guard case .object(let object) = json, let id = object["id"]?.string, let name = object["name"]?.string,
              case .array(let phones) = object["phones"], case .array(let emails) = object["emails"] else {
            throw AMCPError.invalid("Invalid contact record")
        }
        self.init(id: id, name: name, phones: phones.compactMap(\.string), emails: emails.compactMap(\.string))
    }
}
