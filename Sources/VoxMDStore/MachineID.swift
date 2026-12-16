import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Tells apart the machines that share a notes folder through a sync service.
public enum MachineID {
    /// A short, stable name for this machine that is safe to use as a directory name. It is derived from
    /// the operating system's machine identifier but does not reveal it.
    public static func current() -> String {
        digest(systemIdentifier() ?? "host:\(ProcessInfo.processInfo.hostName)")
    }

    /// 64-bit FNV-1a, as 16 hex digits. `Hasher` cannot be used: it is seeded differently in every process.
    static func digest(_ value: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "voxmd:\(value)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    private static func systemIdentifier() -> String? {
        #if canImport(Darwin)
        var bytes = [UInt8](repeating: 0, count: 16)
        var timeout = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&bytes, &timeout) == 0 else { return nil }
        return bytes.map { String($0) }.joined(separator: ".")
        #else
        for path in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
            guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            let id = contents.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty, id != "uninitialized" { return id }
        }
        return nil
        #endif
    }
}
