import Foundation
import Security

protocol KeychainReading {
    func readAPIKey() -> String?
}

/// Stores the Anthropic API key in the macOS Keychain (generic password),
/// scoped to this app's service identifier. Never plaintext.
final class KeychainHelper: KeychainReading, Sendable {
    static let shared = KeychainHelper()

    private let service: String
    private let account: String

    init(service: String = "com.voltcontent.voltwhispr",
         account: String = "anthropic-api-key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    @discardableResult
    func save(_ key: String) -> Bool {
        SecItemDelete(baseQuery as CFDictionary) // idempotent overwrite
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    func readAPIKey() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether a key is stored, checked WITHOUT reading the secret value. An
    /// existence/metadata query (no `kSecReturnData`) so it does NOT trigger the
    /// "wants to use your confidential information" prompt that a data read does.
    /// Lets the UI show a "key saved" indicator without prompting on every open.
    func hasKey() -> Bool {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    func deleteAPIKey() -> Bool {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
