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
}
