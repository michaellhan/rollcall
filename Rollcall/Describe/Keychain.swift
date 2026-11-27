import Foundation
import Security

/// Stores the Anthropic API key in the iOS Keychain. It's saved as synchronizable, so iCloud Keychain carries it
/// to the owner's other devices running Rollcall (when iCloud Keychain is on); if that's refused it's kept on this
/// device only. Readable after first unlock so a describing run can keep going with the screen locked.
enum Keychain {
    private static let service = "com.mhan.rollcall"
    private static let account = "anthropic-api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]  // finds synced and local copies
    }

    /// The saved key, else the test key built in from Secrets.xcconfig (see Config.xcconfig).
    static func apiKey() -> String? {
        savedKey() ?? builtInKey
    }

    static var builtInKey: String? {
        guard let key = (Bundle.main.object(forInfoDictionaryKey: "AnthropicAPIKey") as? String)?
            .trimmingCharacters(in: .whitespaces), key.hasPrefix("sk-") else { return nil }
        return key
    }

    static func savedKey() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setAPIKey(_ key: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return true }
        var q = query
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrSynchronizable as String] = true
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return true }
        q[kSecAttrSynchronizable as String] = false
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
