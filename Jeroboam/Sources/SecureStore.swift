import Foundation
import Security

/// Small values kept in the Keychain, on this phone only. They survive deleting the app and Settings > Erase all my data, so the
/// free allowances (scans, atlas cards, the free level) can't be renewed by reinstalling or erasing (owner, 3 Dec).
enum SecureStore {
    private static let service = "com.ralphgeb.jero.secure"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    static func data(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func set(_ value: Data?, _ key: String) {
        let q = query(key)
        guard let value else { SecItemDelete(q as CFDictionary); return }
        let attrs: [String: Any] = [kSecValueData as String: value]
        if SecItemUpdate(q as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = value
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func string(_ key: String) -> String? { data(key).flatMap { String(data: $0, encoding: .utf8) } }
    static func setString(_ value: String?, _ key: String) { set(value.map { Data($0.utf8) }, key) }
}
