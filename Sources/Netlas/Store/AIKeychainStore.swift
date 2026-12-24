import Foundation
import Security
import Synchronization

struct AIKeychainStore: Sendable {
    static let defaultService = "com.netlas.ai-endpoint-key"

    private final class InMemoryVault: Sendable {
        private let storage = Mutex<[UUID: String]>([:])

        func read(for endpointID: UUID) -> String? {
            storage.withLock { $0[endpointID] }
        }

        func save(_ key: String?, for endpointID: UUID) {
            storage.withLock { map in
                if let cleaned = key.trimmedNonEmpty {
                    map[endpointID] = cleaned
                } else {
                    map.removeValue(forKey: endpointID)
                }
            }
        }

        func delete(for endpointID: UUID) {
            storage.withLock { map in
                _ = map.removeValue(forKey: endpointID)
            }
        }
    }

    let inMemory: Bool
    let service: String
    private let vault: InMemoryVault?

    init(inMemory: Bool = false, service: String = defaultService) {
        self.inMemory = inMemory
        self.service = service
        self.vault = inMemory ? InMemoryVault() : nil
    }

    func readKey(for endpointID: UUID) -> String? {
        if let vault {
            return vault.read(for: endpointID)
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpointID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text.trimmedNonEmpty
    }

    func saveKey(_ key: String?, for endpointID: UUID) {
        if let vault {
            vault.save(key, for: endpointID)
            return
        }

        guard let cleaned = key.trimmedNonEmpty else {
            deleteKey(for: endpointID)
            return
        }
        let encoded = Data(cleaned.utf8)

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpointID.uuidString,
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: encoded,
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = encoded
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    func deleteKey(for endpointID: UUID) {
        if let vault {
            vault.delete(for: endpointID)
            return
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: endpointID.uuidString,
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}
