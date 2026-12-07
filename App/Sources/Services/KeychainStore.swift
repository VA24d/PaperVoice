import Foundation
import Security

/// Minimal generic-password Keychain wrapper. Items are device-local (never synced, never in backups
/// that restore to another device) and readable after the first unlock.
struct KeychainStore: Sendable {
    let service: String

    static let gemini = KeychainStore(service: "local.papervoice.app.gemini")
    private let account = "api-key"

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ].merging(Self.platformAttributes) { $1 }
    }

    /// The Mac build is ad-hoc signed and has no application identifier, so the data protection
    /// keychain refuses it (errSecMissingEntitlement). It uses the login keychain instead.
    private static var platformAttributes: [String: Any] {
        #if targetEnvironment(macCatalyst)
        [kSecUseDataProtectionKeychain as String: false]
        #else
        [:]
        #endif
    }

    func read() -> String? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let s = String(data: data, encoding: .utf8)
        return (s?.isEmpty == false) ? s : nil
    }

    @discardableResult
    func save(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = baseQuery
        add[kSecValueData as String] = data
        #if !targetEnvironment(macCatalyst)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func delete() -> Bool {
        let s = SecItemDelete(baseQuery as CFDictionary)
        return s == errSecSuccess || s == errSecItemNotFound
    }
}
