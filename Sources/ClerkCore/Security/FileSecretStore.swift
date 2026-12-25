import CryptoKit
import Foundation
import Security

public enum SecretStoreError: Error, LocalizedError, Sendable {
    case encryptionFailed
    case decryptionFailed
    case keychainError(OSStatus)
    case invalidData

    public var errorDescription: String? {
        switch self {
        case .encryptionFailed:
            return "Failed to encrypt secrets."
        case .decryptionFailed:
            return "Failed to decrypt secrets."
        case let .keychainError(status):
            return "Keychain operation failed with OSStatus \(status)."
        case .invalidData:
            return "Stored secret data is invalid."
        }
    }
}

public actor FileSecretStore: SecretStore {
    private static let currentKeyPrefix = "io.github.hongyang413.clerk.secretstore.v1:"
    private static let legacyKeyPrefixes = ["com.clerk.secretstore.v1:"]

    private let fileURL: URL
    private let key: SymmetricKey
    private let legacyKeys: [SymmetricKey]
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(
        fileURL: URL = ClerkPaths.defaultSecretsURL,
        masterKey: SymmetricKey? = nil,
        legacyMasterKeys: [SymmetricKey]? = nil
    ) {
        self.fileURL = fileURL
        if let masterKey {
            self.key = masterKey
            self.legacyKeys = legacyMasterKeys ?? []
        } else {
            self.key = Self.deriveLocalMasterKey(prefix: Self.currentKeyPrefix)
            self.legacyKeys = legacyMasterKeys ?? Self.legacyKeyPrefixes.map { Self.deriveLocalMasterKey(prefix: $0) }
        }
    }

    public func get(_ key: String) async throws -> String? {
        let store = try loadStore()
        return store[key]
    }

    public func set(_ value: String, for key: String) async throws {
        var store: [String: String]
        do {
            store = try loadStore()
        } catch SecretStoreError.decryptionFailed {
            store = [:]
        }
        store[key] = value
        try saveStore(store)
    }

    public func delete(_ key: String) async throws {
        var store: [String: String]
        do {
            store = try loadStore()
        } catch SecretStoreError.decryptionFailed {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        store.removeValue(forKey: key)
        try saveStore(store)
    }

    public func allKeys() async throws -> [String] {
        let store = try loadStore()
        return store.keys.sorted()
    }

    private func loadStore() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return [:]
        }
        let encryptedData = try Data(contentsOf: fileURL)
        guard !encryptedData.isEmpty else {
            return [:]
        }
        if let decoded = tryDecrypt(encryptedData, using: key) {
            return decoded
        }
        for legacyKey in legacyKeys {
            if let decoded = tryDecrypt(encryptedData, using: legacyKey) {
                try? saveStore(decoded)
                return decoded
            }
        }
        throw SecretStoreError.decryptionFailed
    }

    private func tryDecrypt(_ encryptedData: Data, using candidateKey: SymmetricKey) -> [String: String]? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            let decrypted = try AES.GCM.open(sealedBox, using: candidateKey)
            return try decoder.decode([String: String].self, from: decrypted)
        } catch {
            return nil
        }
    }

    private func saveStore(_ store: [String: String]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let plaintext = try encoder.encode(store)
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw SecretStoreError.encryptionFailed
        }

        try combined.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }

    public static func deriveLocalMasterKey() -> SymmetricKey {
        deriveLocalMasterKey(prefix: currentKeyPrefix)
    }

    public static func deriveLocalMasterKey(prefix: String) -> SymmetricKey {
        var uuid = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var timeout = timespec(tv_sec: 1, tv_nsec: 0)
        let result = withUnsafeMutablePointer(to: &uuid) { ptr -> Int32 in
            ptr.withMemoryRebound(to: UInt8.self, capacity: 16) { bytePtr in
                gethostuuid(bytePtr, &timeout)
            }
        }

        var material = Data(prefix.utf8)
        if result == 0 {
            withUnsafeBytes(of: uuid) { material.append(contentsOf: $0) }
        } else {
            material.append(Data(NSUserName().utf8))
        }
        var uid = getuid()
        withUnsafeBytes(of: &uid) { material.append(contentsOf: $0) }

        let digest = SHA256.hash(data: material)
        return SymmetricKey(data: digest)
    }
}

/// Keychain-backed SecretStore for Developer ID signed builds.
public final class KeychainSecretStore: SecretStore, Sendable {
    private let service: String
    private let useDataProtectionKeychain: Bool

    public init(service: String = "io.github.hongyang413.clerk.secrets", useDataProtectionKeychain: Bool = true) {
        self.service = service
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    public func get(_ key: String) async throws -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainError(status)
        }
        guard let data = item as? Data, let string = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.invalidData
        }
        return string
    }

    public func set(_ value: String, for key: String) async throws {
        let data = Data(value.utf8)
        let query = baseQuery(for: key)
        let update: [String: Any] = [kSecValueData as String: data]

        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SecretStoreError.keychainError(addStatus)
            }
            return
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainError(status)
        }
    }

    public func delete(_ key: String) async throws {
        let query = baseQuery(for: key)
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw SecretStoreError.keychainError(status)
        }
    }

    public func allKeys() async throws -> [String] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }

        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.keychainError(status)
        }
        guard let array = items as? [[String: Any]] else {
            return []
        }
        return array.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    private func baseQuery(for key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }
}
