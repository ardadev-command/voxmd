import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case lockFailed(path: String, errno: Int32)
    case machineNameTaken(name: String, claimFile: String)
    case machineNameNotSet

    public var description: String {
        switch self {
        case .lockFailed(let path, let code):
            "Could not lock \(path): \(String(cString: strerror(code)))"
        case .machineNameTaken(let name, let claimFile):
            "output.machine_name \"\(name)\" is already used by another machine. Choose a different name here, "
                + "or delete \(claimFile) in the notes folder if that machine is gone."
        case .machineNameNotSet:
            "output.machine_name is not set. Set a name for this machine in the config first."
        }
    }
}

/// Advisory inter-process lock (`flock`) so several voxmd processes never interleave writes.
enum FileLock {
    static func withExclusiveLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw StoreError.lockFailed(path: url.path, errno: errno) }
        defer { close(descriptor) }

        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw StoreError.lockFailed(path: url.path, errno: errno)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Takes the lock without waiting. Returns the locked descriptor, to be passed to `unlock`, or `nil` if
    /// someone else holds the lock. The kernel drops the lock if the process dies.
    static func tryLock(at url: URL) throws -> Int32? {
        // Close-on-exec: a child process must not inherit the descriptor and keep the lock alive.
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw StoreError.lockFailed(path: url.path, errno: errno) }

        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            close(descriptor)
            if code == EWOULDBLOCK { return nil }
            throw StoreError.lockFailed(path: url.path, errno: code)
        }
        return descriptor
    }

    static func unlock(_ descriptor: Int32) {
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}
