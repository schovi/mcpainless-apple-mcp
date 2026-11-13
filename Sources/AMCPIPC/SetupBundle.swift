import Foundation
import AMCPCore

public enum SetupBundle {
    public static let identifier = "cz.schovi.amcp"
    public static let executables = ["amcp", "amcpd", "amcp-reader-helper", "amcp-reminders-helper", "amcp-contacts-helper"]
    public static let remindersUsage = "AMCP needs access to expose your reminders locally. Changes require enabling Reminders writes in AMCP."
    public static let messagesUsage = "AMCP sends messages through Messages when you allow sending in its settings."
    public static let contactsUsage = "AMCP reads your contacts locally to show names for message senders and to search contacts. It never changes contacts."

    public static func prepare(sourceDirectory: URL, paths: DataPaths) throws -> URL {
        let manager = FileManager.default
        let destination = paths.root.appendingPathComponent("AMCP.app", isDirectory: true)
        for name in executables {
            guard manager.isExecutableFile(atPath: sourceDirectory.appendingPathComponent(name).path) else {
                throw AMCPError.unavailable("Missing companion executable: \(name). Run swift build first.")
            }
        }
        if manager.fileExists(atPath: destination.path) {
            let attributes = try manager.attributesOfItem(atPath: destination.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  Bundle(url: destination)?.bundleIdentifier == identifier else {
                throw AMCPError.denied("Refusing to replace an unmanaged AMCP.app")
            }
            let currentDirectory = destination.appendingPathComponent("Contents/MacOS")
            let current = Bundle(url: destination)
            if current?.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") as? String == remindersUsage
                && current?.object(forInfoDictionaryKey: "NSContactsUsageDescription") as? String == contactsUsage
                && current?.object(forInfoDictionaryKey: "NSAppleEventsUsageDescription") as? String == messagesUsage
                && current?.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true
                && executables.allSatisfy({ name in
                manager.contentsEqual(atPath: sourceDirectory.appendingPathComponent(name).path, andPath: currentDirectory.appendingPathComponent(name).path)
            }) { return destination }
        }
        try privateDirectory(paths.root)
        let staging = paths.root.appendingPathComponent(".AMCP-\(UUID().uuidString).app")
        defer { try? manager.removeItem(at: staging) }
        let binaryDirectory = staging.appendingPathComponent("Contents/MacOS")
        try manager.createDirectory(at: binaryDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        for name in executables {
            let target = binaryDirectory.appendingPathComponent(name)
            try manager.copyItem(at: sourceDirectory.appendingPathComponent(name), to: target)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        }
        let info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleName": "AMCP", "CFBundleDisplayName": "AMCP",
            "CFBundleExecutable": "amcpd", "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
            "CFBundleShortVersionString": "0.1.0", "LSMinimumSystemVersion": "14.0",
            "NSPrincipalClass": "NSApplication", "NSHighResolutionCapable": true,
            // No Dock icon. The window and the menu bar item are the app's whole surface.
            "LSUIElement": true,
            "NSRemindersFullAccessUsageDescription": remindersUsage,
            "NSContactsUsageDescription": contactsUsage,
            "NSAppleEventsUsageDescription": messagesUsage,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: staging.appendingPathComponent("Contents/Info.plist"))
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else { try manager.moveItem(at: staging, to: destination) }
        return destination
    }
}
