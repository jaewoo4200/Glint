import Foundation
import Security
import LocalAuthentication

public actor AssistantKeychain: AssistantKeyStoring {
    private let service = "com.jaewoolee.Glint.cleanup-assistant"
    public init() {}
    private func query(_ provider: AssistantProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: provider.rawValue]
    }
    public func contains(_ provider: AssistantProvider) throws -> Bool {
        var q = query(provider)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnAttributes as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(q as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw AssistantFailure.credentials }
        return true
    }
    public func read(_ provider: AssistantProvider) throws -> String? {
        var q = query(provider)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw AssistantFailure.credentials }
        return key
    }
    public func save(_ key: String, for provider: AssistantProvider) throws {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AssistantFailure.configuration }
        let data = Data(key.utf8)
        let q = query(provider)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var insert = q
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw AssistantFailure.credentials }
        } else if status != errSecSuccess { throw AssistantFailure.credentials }
    }
    public func remove(_ provider: AssistantProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AssistantFailure.credentials }
    }
}
