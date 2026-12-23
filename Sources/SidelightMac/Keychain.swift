import Foundation
import Security

/// Stores one API key per server host, so a key entered for one provider is never sent to another.
public enum Keychain {
    private static let service = "org.sidelight.apikey"

    private static func query(_ host: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: host.lowercased()]
    }

    public static func key(for host: String) -> String? {
        var q = query(host)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Checks for a key without reading it.
    public static func hasKey(for host: String) -> Bool {
        SecItemCopyMatching(query(host) as CFDictionary, nil) == errSecSuccess
    }

    /// Pass nil to delete the key. Returns nil on success, or a message to show.
    public static func set(_ key: String?, for host: String) -> String? {
        let deleted = SecItemDelete(query(host) as CFDictionary)
        guard let key, !key.isEmpty else {
            return deleted == errSecSuccess || deleted == errSecItemNotFound ? nil : message(deleted)
        }
        var q = query(host)
        q[kSecValueData] = Data(key.utf8)
        q[kSecAttrLabel] = "Sidelight API key (\(host))"
        let status = SecItemAdd(q as CFDictionary, nil)
        return status == errSecSuccess ? nil : message(status)
    }

    private static func message(_ status: OSStatus) -> String {
        "Keychain: " + ((SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)")
    }
}
