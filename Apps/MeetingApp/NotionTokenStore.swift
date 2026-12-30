import Foundation
import MeetingCore
import Security

private struct KeychainItem {
    let service: String
    let account: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() throws -> Data? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return data
    }

    func save(_ data: Data?) throws {
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }
}

private struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { "Could not access the macOS Keychain (OSStatus \(status))." }
}

enum NotionTokenStore {
    private static let item = KeychainItem(service: "com.nefelim584.MeetSummary.notion", account: "integration-token")

    static func load() -> String? {
        guard let data = try? item.load() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        try item.save(trimmed.isEmpty ? nil : Data(trimmed.utf8))
    }
}

struct LLMKeyStore {
    private let item: KeychainItem

    init(profile: LLMProviderProfile) {
        item = KeychainItem(service: "com.nefelim584.MeetSummary.llm", account: profile.credentialAccount)
    }

    func load() throws -> LLMCredentials {
        guard let data = try item.load() else { return LLMCredentials() }
        return try JSONDecoder().decode(LLMCredentials.self, from: data)
    }

    func save(_ credentials: LLMCredentials) throws {
        try item.save(credentials == LLMCredentials() ? nil : JSONEncoder().encode(credentials))
    }
}
