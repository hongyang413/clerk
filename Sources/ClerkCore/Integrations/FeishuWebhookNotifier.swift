import CryptoKit
import Foundation

public final class FeishuWebhookNotifier: Notifier, Sendable {
    public let id = "feishu_webhook"
    public let displayName = "飞书群机器人 Webhook"

    public let webhookURL: String
    public let signingSecret: String?
    private let session: URLSession
    private let nowProvider: @Sendable () -> Date

    public init(
        webhookURL: String,
        signingSecret: String? = nil,
        session: URLSession = .shared,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.webhookURL = webhookURL
        self.signingSecret = signingSecret
        self.session = session
        self.nowProvider = nowProvider
    }

    public static func computeSignature(timestamp: String, secret: String) -> String {
        let stringToSign = "\(timestamp)\n\(secret)"
        let key = SymmetricKey(data: Data(stringToSign.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(), using: key)
        return Data(mac).base64EncodedString()
    }

    public func validateConfig() async throws {
        _ = try validatedURL()
    }

    public func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
        let url = try validatedURL()
        let feishuDocURL = archives.first(where: { $0.targetID == "feishu_doc" })?.location
        let card = FeishuBotCardNotifier.makeInteractiveCard(artifact: artifact, feishuDocURL: feishuDocURL)
        try await sendCard(card, to: url)
    }

    public func sendTest() async throws {
        let url = try validatedURL()
        let testArtifact = MeetingArtifact(
            recordingID: "test-\(UUID().uuidString)",
            title: "Clerk 飞书 Webhook 通知测试",
            category: .personalNote,
            recordedAt: nowProvider(),
            duration: 42,
            summary: "这是一条来自 Clerk（书记员）的测试通知卡片，说明飞书群机器人 Webhook 配置已生效。",
            actionItems: [
                ActionItem(description: "确认飞书群机器人可正常接收纪要摘要卡片", owner: "Clerk", due: nil),
            ],
            decisions: [],
            keyTopics: ["测试"],
            cleanedTranscript: [],
            rawTranscript: []
        )
        let card = FeishuBotCardNotifier.makeInteractiveCard(artifact: testArtifact, feishuDocURL: nil)
        try await sendCard(card, to: url)
    }

    private func validatedURL() throws -> URL {
        let trimmed = webhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              url.host != nil else {
            throw IntegrationError.invalidConfiguration("飞书 Webhook 地址无效")
        }
        guard scheme == "https" else {
            throw IntegrationError.invalidConfiguration("飞书 Webhook 地址必须使用 https://")
        }
        return url
    }

    private func sendCard(_ card: [String: AnySendable], to url: URL) async throws {
        var payload: [String: AnySendable] = [
            "msg_type": .string("interactive"),
            "card": .object(card),
        ]

        if let secret = signingSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !secret.isEmpty {
            let timestamp = String(Int(nowProvider().timeIntervalSince1970))
            let sign = Self.computeSignature(timestamp: timestamp, secret: secret)
            payload["timestamp"] = .string(timestamp)
            payload["sign"] = .string(sign)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw IntegrationError.networkError("Non-HTTP response from Feishu Webhook endpoint")
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw IntegrationError.httpError(statusCode: httpResponse.statusCode, body: body)
        }

        let decoded: WebhookResponse
        do {
            decoded = try JSONDecoder().decode(WebhookResponse.self, from: data)
        } catch {
            throw IntegrationError.decodingError("Failed to decode Feishu Webhook response: \(error.localizedDescription)")
        }

        if let code = decoded.code, code != 0 {
            throw IntegrationError.apiError(code: code, message: decoded.msg ?? "Webhook returned code \(code)")
        }
        if let statusCode = decoded.statusCode, statusCode != 0 {
            throw IntegrationError.apiError(code: statusCode, message: decoded.statusMessage ?? "Webhook returned StatusCode \(statusCode)")
        }
    }
}

private struct WebhookResponse: Decodable {
    let code: Int?
    let msg: String?
    let statusCode: Int?
    let statusMessage: String?

    enum CodingKeys: String, CodingKey {
        case code
        case msg
        case statusCode = "StatusCode"
        case statusMessage = "StatusMessage"
    }
}
