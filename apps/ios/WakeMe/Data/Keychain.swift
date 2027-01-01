import Foundation
import Security

/// Small Keychain wrapper. Items are this-device-only and readable after first unlock,
/// so signing receipts after an alarm works while the device is locked. On a Mac this is the
/// data-protection keychain, the same one iPhone uses; a build without a signing team can't use it,
/// so such a local build simply doesn't stay signed in (nothing falls back to a plain file).
enum Keychain {
    private static let service = "app.wakeme.ios"

    private static func item(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func set(_ data: Data, for key: String) {
        let query = item(key)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func data(for key: String) -> Data? {
        var query = item(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func string(for key: String) -> String? { data(for: key).flatMap { String(data: $0, encoding: .utf8) } }
    static func set(_ string: String, for key: String) { set(Data(string.utf8), for: key) }

    static func delete(_ key: String) {
        SecItemDelete(item(key) as CFDictionary)
    }
}
