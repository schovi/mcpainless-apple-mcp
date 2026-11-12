import Foundation

/// App behavior that is not access policy. Both the setup app and the service read it.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Off: the service is registered for the current login session only and starts when AMCP is opened.
    public var startAtLogin = true
    public var showInMenuBar = true
    public init() {}
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startAtLogin = try container.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? true
        showInMenuBar = try container.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
    }
    public static func load(from url: URL) throws -> AppSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppSettings() }
        return try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: url))
    }
    public func save(to url: URL) throws {
        try privateDirectory(url.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
