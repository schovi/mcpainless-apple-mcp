import Foundation
import Darwin
import AMCPCore

public enum LocalSocket {
    private static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw AMCPError.invalid("Unix socket path exceeds 103 bytes; set AMCP_SOCKET_PATH") }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
    private static func withAddress<T>(_ path: String, _ operation: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var value = try address(path)
        return withUnsafePointer(to: &value) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { operation($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    public static func verifyPeer(_ descriptor: Int32) throws {
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(descriptor, &user, &group) == 0, user == geteuid() else { throw AMCPError.denied("Socket peer UID mismatch") }
    }
    /// Returns nil when no daemon listens. A full accept queue refuses connections like a dead socket does,
    /// so callers that expect a running daemon pass `refusedRetries` before they treat it as absent.
    public static func connect(path: String, refusedRetries: Int = 0) throws -> Int32? {
        for attempt in 0...refusedRetries {
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw AMCPError.unavailable("Cannot create Unix socket") }
            _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            var succeeded = false
            defer { if !succeeded { close(descriptor) } }
            let code: Int32 = try withAddress(path) { Darwin.connect(descriptor, $0, $1) == 0 ? 0 : errno }
            if code == 0 {
                try verifyPeer(descriptor)
                succeeded = true
                return descriptor
            }
            if code == ENOENT { return nil }
            guard code == ECONNREFUSED else { throw AMCPError.denied("Cannot connect to daemon socket") }
            if attempt < refusedRetries { Thread.sleep(forTimeInterval: 0.05) }
        }
        return nil
    }
    public static func listen(path: String) throws -> Int32 {
        var metadata = stat()
        if lstat(path, &metadata) == 0 {
            guard metadata.st_uid == geteuid(), metadata.st_mode & S_IFMT == S_IFSOCK else { throw AMCPError.denied("Refusing to replace non-owned socket path") }
            if let existing = try connect(path: path) { close(existing); throw AMCPError.unavailable("Daemon already running") }
            guard unlink(path) == 0 else { throw AMCPError.unavailable("Cannot remove stale socket") }
        } else if errno != ENOENT { throw AMCPError.unavailable("Cannot inspect socket path") }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw AMCPError.unavailable("Cannot create listener") }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var succeeded = false
        defer { if !succeeded { close(descriptor) } }
        guard try withAddress(path, { Darwin.bind(descriptor, $0, $1) }) == 0,
              chmod(path, 0o600) == 0, Darwin.listen(descriptor, SOMAXCONN) == 0 else { throw AMCPError.unavailable("Cannot bind private daemon socket") }
        succeeded = true
        return descriptor
    }
    public static func accept(_ listener: Int32) throws -> Int32 {
        var descriptor: Int32
        repeat { descriptor = Darwin.accept(listener, nil, nil) } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else { throw AMCPError.unavailable("Cannot accept local client") }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        do { try verifyPeer(descriptor); return descriptor }
        catch { close(descriptor); throw error }
    }
    public static func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw AMCPError.unavailable("Local connection closed") }
                offset += count
            }
        }
    }
    public static func relay(_ descriptor: Int32) throws {
        let writer = dup(descriptor)
        guard writer >= 0 else { throw AMCPError.unavailable("Cannot duplicate socket") }
        DispatchQueue.global().async {
            defer { shutdown(writer, SHUT_WR); close(writer) }
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { return }
                if (try? write(Data(buffer.prefix(count)), to: writer)) == nil { return }
            }
        }
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 { return }
            guard count > 0 else { throw AMCPError.unavailable("Cannot read daemon response") }
            try write(Data(buffer.prefix(count)), to: STDOUT_FILENO)
        }
    }
}
