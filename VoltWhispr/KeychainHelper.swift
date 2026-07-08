import Foundation
import Security

protocol KeychainReading {
    func readAPIKey() -> String?
}

/// Stores the Anthropic API key in the macOS Keychain (generic password),
/// scoped to this app's service identifier. Never plaintext.
final class KeychainHelper: KeychainReading {
    // Safe: all stored state below is an immutable `let` set once at init,
    // and the underlying Security framework calls are thread-safe, so the
    // shared instance has no mutable state that could race across threads.
    nonisolated(unsafe) static let shared = KeychainHelper()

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

    @discardableResult
    func deleteAPIKey() -> Bool {
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
