import Foundation

/// Where API keys can be kept so that they are neither in the config file nor in the environment: the
/// Keychain on macOS, the Secret Service (GNOME Keyring, KWallet) through `secret-tool` on Linux.
///
/// A secret is addressed by a short name chosen by the user (`voxmd secret set <name>`) and referenced from
/// the config (`llm.api_key_secret`). Values are never logged and never printed.
public protocol SecretStore: Sendable {
    /// The stored value, or `nil` when nothing is stored under `name`.
    func secret(named name: String) throws -> String?
    /// Stores `value`, replacing an earlier one.
    func save(_ value: String, named name: String) throws
    /// Removes the secret. Returns whether there was one.
    @discardableResult
    func remove(named name: String) throws -> Bool
}

public enum SecretError: Error, Equatable, CustomStringConvertible {
    case invalidName(String)
    case unavailable(String)
    case failed(String)

    public var description: String {
        switch self {
        case .invalidName(let name):
            "\"\(name)\" is not a valid secret name; use 1 to 64 letters, digits, \".\", \"_\" or \"-\"."
        case .unavailable(let reason): reason
        case .failed(let reason): reason
        }
    }
}

public enum SecretName {
    /// The same rule `ConfigLoader` applies to the `*_secret` settings. The name ends up in command arguments
    /// and keychain attributes, so it is kept to a plain character set.
    public static func isValid(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count)
            && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
    }

    static func validate(_ name: String) throws {
        guard isValid(name) else { throw SecretError.invalidName(name) }
    }
}

/// Finds an API key: the environment variable wins, so a one-off override or a CI job needs no store; the
/// named secret is the fallback.
public enum SecretResolver {
    /// - Parameters:
    ///   - environmentVariable: The variable named in the config (`api_key_env`).
    ///   - secretName: The stored secret named in the config (`api_key_secret`); empty means none.
    ///   - warn: Told when the store was asked and failed. A broken store must not stop a recording.
    public static func resolve(
        environmentVariable: String,
        secretName: String,
        environment: [String: String],
        store: any SecretStore,
        warn: (String) -> Void
    ) -> String? {
        if let value = environment[environmentVariable], !value.isEmpty { return value }
        guard !secretName.isEmpty else { return nil }
        do {
            return try store.secret(named: secretName)
        } catch {
            warn("could not read the secret \"\(secretName)\": \(error)")
            return nil
        }
    }
}

public enum PlatformSecretStore {
    /// The store of this system: Keychain on macOS, `secret-tool` elsewhere.
    public static func current() -> any SecretStore {
        #if os(macOS)
        KeychainSecretStore()
        #else
        SecretToolStore()
        #endif
    }
}
