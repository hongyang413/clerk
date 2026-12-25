import CryptoKit
import Foundation
import Testing
@testable import ClerkCore

@Suite("FileSecretStore Tests")
struct FileSecretStoreTests {
    @Test("Encrypts secrets with 0600 permissions and rejects wrong key")
    func secretStoreRoundTripAndPermissions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-secrets-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appendingPathComponent("secrets.enc")
        let key1 = SymmetricKey(size: .bits256)
        let store = FileSecretStore(fileURL: secretsURL, masterKey: key1)

        #expect(try await store.get(SecretKeys.aiAPIKey) == nil)
        try await store.set("sk-secret-123", for: SecretKeys.aiAPIKey)
        try await store.set("fs-secret-456", for: SecretKeys.feishuAppSecret)

        #expect(try await store.get(SecretKeys.aiAPIKey) == "sk-secret-123")
        #expect(try await store.allKeys() == [SecretKeys.aiAPIKey, SecretKeys.feishuAppSecret])

        let attrs = try FileManager.default.attributesOfItem(atPath: secretsURL.path)
        let perms = attrs[.posixPermissions] as? Int
        #expect(perms == 0o600)

        // Wrong key should fail decryption
        let wrongKeyStore = FileSecretStore(fileURL: secretsURL, masterKey: SymmetricKey(size: .bits256))
        await #expect(throws: SecretStoreError.self) {
            _ = try await wrongKeyStore.get(SecretKeys.aiAPIKey)
        }

        try await store.delete(SecretKeys.aiAPIKey)
        #expect(try await store.get(SecretKeys.aiAPIKey) == nil)
        #expect(try await store.get(SecretKeys.feishuAppSecret) == "fs-secret-456")
    }

    @Test("Migrates secrets encrypted with legacy key to current key")
    func migratesLegacyEncryptedSecrets() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-secrets-migrate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appendingPathComponent("secrets.enc")
        let legacyKey = SymmetricKey(size: .bits256)
        let newKey = SymmetricKey(size: .bits256)

        let legacyStore = FileSecretStore(fileURL: secretsURL, masterKey: legacyKey)
        try await legacyStore.set("sk-legacy-123", for: SecretKeys.aiAPIKey)
        try await legacyStore.set("fs-legacy-456", for: SecretKeys.feishuAppSecret)

        let migratedStore = FileSecretStore(
            fileURL: secretsURL,
            masterKey: newKey,
            legacyMasterKeys: [legacyKey]
        )
        #expect(try await migratedStore.get(SecretKeys.aiAPIKey) == "sk-legacy-123")
        #expect(try await migratedStore.get(SecretKeys.feishuAppSecret) == "fs-legacy-456")

        // After transparent migration, a store with only the new key should read directly.
        let newOnlyStore = FileSecretStore(fileURL: secretsURL, masterKey: newKey)
        #expect(try await newOnlyStore.get(SecretKeys.aiAPIKey) == "sk-legacy-123")
        #expect(try await newOnlyStore.get(SecretKeys.feishuAppSecret) == "fs-legacy-456")
    }

    @Test("Recovers on set and delete when secrets file is unreadable")
    func recoversOnSetAndDeleteWhenUnreadable() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-secrets-recover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appendingPathComponent("secrets.enc")
        let keyA = SymmetricKey(size: .bits256)
        let keyB = SymmetricKey(size: .bits256)

        let storeA = FileSecretStore(fileURL: secretsURL, masterKey: keyA)
        try await storeA.set("old-secret", for: SecretKeys.aiAPIKey)

        let storeB = FileSecretStore(fileURL: secretsURL, masterKey: keyB)
        await #expect(throws: SecretStoreError.self) {
            _ = try await storeB.get(SecretKeys.aiAPIKey)
        }

        try await storeB.set("new-key", for: SecretKeys.aiAPIKey)
        #expect(try await storeB.get(SecretKeys.aiAPIKey) == "new-key")
        let attrs = try FileManager.default.attributesOfItem(atPath: secretsURL.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)

        // Corrupted bytes should also be removed cleanly by delete(_:).
        try Data("not-valid-ciphertext".utf8).write(to: secretsURL, options: .atomic)
        try await storeB.delete(SecretKeys.aiAPIKey)
        #expect(!FileManager.default.fileExists(atPath: secretsURL.path))
    }

    @Test("Stores independent API keys per AI provider")
    func storesIndependentPerProviderAIKeys() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-secrets-providers-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let secretsURL = tempDir.appendingPathComponent("secrets.enc")
        let store = FileSecretStore(fileURL: secretsURL, masterKey: SymmetricKey(size: .bits256))

        try await store.set("sk-deepseek", for: SecretKeys.aiAPIKey(for: .deepSeek))
        try await store.set("sk-dashscope", for: SecretKeys.aiAPIKey(for: .dashScope))

        #expect(try await store.get(SecretKeys.aiAPIKey(for: .deepSeek)) == "sk-deepseek")
        #expect(try await store.get(SecretKeys.aiAPIKey(for: .dashScope)) == "sk-dashscope")
        #expect(try await store.get(SecretKeys.aiAPIKey(for: .openAI)) == nil)

        try await store.delete(SecretKeys.aiAPIKey(for: .deepSeek))
        #expect(try await store.get(SecretKeys.aiAPIKey(for: .deepSeek)) == nil)
        #expect(try await store.get(SecretKeys.aiAPIKey(for: .dashScope)) == "sk-dashscope")
    }
}
