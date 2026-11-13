import Foundation
import AMCPCore

/// Reading every contact takes seconds, and every Messages call needs the names.
/// Process-wide, because each request arrives on its own connection and a per-connection cache would never hit.
actor ContactCache {
    static let shared = ContactCache()
    let lifetime: TimeInterval
    init(lifetime: TimeInterval = 120) { self.lifetime = lifetime }
    private var entries: [String: (index: ContactIndex, loaded: Date)] = [:]
    private var refreshing: Set<String> = []
    /// An index older than `lifetime` is still returned at once and replaced in the background, so a call never waits for Contacts after the first load.
    /// `maximumAge` makes the caller wait for a new index instead. Use it when the answer would be "not found".
    // shortcut: a contact edited while the service was idle shows its old name on the next call only; listen for CNContactStoreDidChange if that matters.
    func index(key: String, maximumAge: TimeInterval = .infinity, load: @escaping @Sendable () throws -> ContactIndex) throws -> ContactIndex {
        guard let entry = entries[key], Date().timeIntervalSince(entry.loaded) < maximumAge else {
            let index = try load()
            entries[key] = (index, Date())
            return index
        }
        if Date().timeIntervalSince(entry.loaded) >= lifetime, refreshing.insert(key).inserted {
            Task.detached { await self.store(try? load(), key: key) }
        }
        return entry.index
    }
    private func store(_ index: ContactIndex?, key: String) {
        refreshing.remove(key)
        // A failed refresh keeps the old index; the next call tries again.
        if let index { entries[key] = (index, Date()) }
    }
}
