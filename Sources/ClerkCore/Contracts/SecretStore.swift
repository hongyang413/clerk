import Foundation

public enum SecretKeys {
    public static let aiAPIKey = "ai.api_key"
    public static let feishuAppSecret = "feishu.app_secret"
    public static let feishuWebhookSecret = "feishu.webhook_secret"

    public static func aiAPIKey(for provider: AIProviderPreset) -> String {
        "ai.api_key.\(provider.rawValue)"
    }
}

public protocol SecretStore: Sendable {
    func get(_ key: String) async throws -> String?
    func set(_ value: String, for key: String) async throws
    func delete(_ key: String) async throws
    func allKeys() async throws -> [String]
}
