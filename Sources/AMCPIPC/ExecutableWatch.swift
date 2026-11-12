import Foundation
import Darwin

/// The file a process started from. macOS identifies a running process by its executable on disk.
public struct ExecutableIdentity: Equatable, Sendable {
    public let device: Int32
    public let inode: UInt64
    public init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev; inode = info.st_ino
    }
}

public enum ExecutableWatch {
    /// Calls `onReplaced` once the file at `path` is no longer the one this process started from.
    /// After an update replaces the executable, macOS can no longer identify the old process and denies it every permission.
    public static func start(path: String = Bundle.main.executablePath ?? CommandLine.arguments[0], every interval: TimeInterval = 2, onReplaced: @escaping @Sendable () -> Void) {
        let original = ExecutableIdentity(path: path)
        Thread.detachNewThread {
            while ExecutableIdentity(path: path) == original { Thread.sleep(forTimeInterval: interval) }
            onReplaced()
        }
    }
}
