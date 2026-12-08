import Foundation
import Security

/// Pairing keys, kept in the Keychain (never in preferences or files).
public enum RemoteKeychain {
    #if os(macOS)
    // The Mac's keychain locks each item to the app that saved it, and builds signed before
    // Timbre's Developer ID can't be opened or replaced by later ones. A name of its own keeps
    // Developer ID builds clear of those leftovers (and of keychain prompts about them).
    private static let service = "app.timbre.pairing"
    #else
    private static let service = "app.timbre.remote"
    #endif

    public static func save(_ key: Data, account: String) {
        delete(account: account)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecValueData as String: key,
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(item as CFDictionary, nil)
    }

    public static func load(account: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    public static func delete(account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}
