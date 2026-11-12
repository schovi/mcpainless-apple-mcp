import Foundation
import AMCPCore

/// Reading every contact takes seconds, and every Messages call needs the names.
/// Process-wide, because each request arrives on its own connection and a per-connection cache would never hit.
actor ContactCache {
    static let shared = ContactCache()
    // shortcut: a contact edited in the last two minutes can show its old name; listen for CNContactStoreDidChange if that matters.
    static let lifetime: TimeInterval = 120
    private var entries: [String: (index: ContactIndex, loaded: Date)] = [:]
    func index(key: String, load: @Sendable () throws -> ContactIndex) throws -> ContactIndex {
        if let entry = entries[key], Date().timeIntervalSince(entry.loaded) < Self.lifetime { return entry.index }
        let index = try load()
        entries[key] = (index, Date())
        return index
    }
}
