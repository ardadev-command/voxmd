#if os(macOS)
import Foundation
import Security

/// Secrets as generic passwords in the user's login keychain: `service = voxmd`, `account = <name>`.
///
/// The Security framework is used directly rather than the `security` program, whose `-w` option would put
/// the secret in the argument list. macOS ties a keychain item's access list to the program that created
/// it, so a rebuilt (differently signed) `voxmd` may be asked for permission once; "Always Allow" settles it.
public struct KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "voxmd") {
        self.service = service
    }

    private func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
    }

    public func secret(named name: String) throws -> String? {
        try SecretName.validate(name)
        var request = query(name)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            let value = String(decoding: data, as: UTF8.self)
            return value.isEmpty ? nil : value
        case errSecItemNotFound:
            return nil
        default:
            throw SecretError.failed(Self.explain(status))
        }
    }

    public func save(_ value: String, named name: String) throws {
        try SecretName.validate(name)
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(name) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SecretError.failed(Self.explain(status)) }

        var item = query(name)
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "voxmd: \(name)"
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw SecretError.failed(Self.explain(added)) }
    }

    @discardableResult
    public func remove(named name: String) throws -> Bool {
        try SecretName.validate(name)
        let status = SecItemDelete(query(name) as CFDictionary)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw SecretError.failed(Self.explain(status))
        }
    }

    private static func explain(_ status: OSStatus) -> String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "Keychain: \(message) (\(status))"
    }
}
#endif
