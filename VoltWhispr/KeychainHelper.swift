import Foundation
import Security

protocol KeychainReading: Sendable {
    func apiKey(for provider: CloudProvider) -> String?
}

/// Stores each cloud provider's API key in the macOS Keychain (generic
/// password), scoped to this app's service identifier and the provider's own
/// account name. Never plaintext.
///
/// One item per provider, so keys coexist and the user can switch engines
/// without re-entering anything. `CloudProvider.keychainAccount` supplies the
/// account name — Claude's is unchanged from the single-provider build, so an
/// existing saved key is found as-is.
final class KeychainHelper: KeychainReading, Sendable {
    static let shared = KeychainHelper()

    private let service: String

    init(service: String = "com.voltcontent.voltwhispr") {
        self.service = service
    }

    private func baseQuery(_ provider: CloudProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.keychainAccount,
        ]
    }

    @discardableResult
    func save(_ key: String, for provider: CloudProvider) -> Bool {
        SecItemDelete(baseQuery(provider) as CFDictionary) // idempotent overwrite
        var attributes = baseQuery(provider)
        attributes[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func apiKey(for provider: CloudProvider) -> String? {
        var query = baseQuery(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a key is stored for `provider`, checked WITHOUT reading the secret
    /// value. An existence/metadata query (no `kSecReturnData`) so it does NOT
    /// trigger the "wants to use your confidential information" prompt that a
    /// data read does. Lets the UI show a "key saved" indicator without
    /// prompting on every open.
    func hasKey(for provider: CloudProvider) -> Bool {
        var query = baseQuery(provider)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func deleteAPIKey(for provider: CloudProvider) -> Bool {
        let status = SecItemDelete(baseQuery(provider) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
