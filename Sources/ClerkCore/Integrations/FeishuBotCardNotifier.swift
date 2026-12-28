import Foundation

public final class FeishuBotCardNotifier: Notifier, Sendable {
    public let id = "feishu_bot_card"
    public let displayName = "飞书消息"

    public let authClient: FeishuAuthClient
    public let receiveID: String
    public let receiveIDType: FeishuReceiveIDType
    public let baseURL: URL
    private let session: URLSession

    public init(
        authClient: FeishuAuthClient,
        receiveID: String,
        receiveIDType: FeishuReceiveIDType = .openID,
        baseURL: URL = URL(string: "https://open.feishu.cn")!,
        session: URLSession = .shared
    ) {
        self.authClient = authClient
        self.receiveID = receiveID
        self.receiveIDType = receiveIDType
        self.baseURL = baseURL
        self.session = session
    }

    public static func makeDocLinkText(artifact: MeetingArtifact, feishuDocURL: String) -> String {
        let durationText = LocalMarkdownArchive.formatDuration(artifact.duration)
        return "\(artifact.title)（\(durationText)）\n\(feishuDocURL)"
    }

    public func validateConfig() async throws {
        let trimmed = receiveID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw IntegrationError.invalidConfiguration("Feishu receive_id is empty")
        }
        _ = try await authClient.tenantAccessToken()
    }

    public func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
        try await validateConfig()

        let feishuDocURL = archives.first(where: { $0.targetID == "feishu_doc" })?.location
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let feishuDocURL, !feishuDocURL.isEmpty else {
            throw IntegrationError.invalidConfiguration("未生成飞书云文档，无法推送文档链接（请检查飞书归档目录配置）")
        }

        let text = Self.makeDocLinkText(artifact: artifact, feishuDocURL: feishuDocURL)
        try await sendTextMessage(text: text, uuid: UUID().uuidString)
    }

    public func sendTest() async throws {
        try await validateConfig()
        try await sendTextMessage(
            text: "Clerk 飞书推送测试成功，后续新录音将自动推送飞书云文档链接。",
            uuid: UUID().uuidString
        )
    }

    private func sendTextMessage(text: String, uuid: String) async throws {
        let token = try await authClient.tenantAccessToken()

        let contentData = try JSONEncoder().encode(TextMessageContent(text: text))
        guard let contentJSONString = String(data: contentData, encoding: .utf8) else {
            throw IntegrationError.decodingError("Failed to encode Feishu text message JSON")
        }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/im/v1/messages"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "receive_id_type", value: receiveIDType.rawValue),
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            SendMessageRequest(
                receiveID: receiveID.trimmingCharacters(in: .whitespacesAndNewlines),
                msgType: "text",
                content: contentJSONString,
                uuid: uuid
            )
        )

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw IntegrationError.networkError("Non-HTTP response from Feishu IM API")
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw IntegrationError.httpError(statusCode: httpResponse.statusCode, body: body)
        }

        let decoded: SendMessageResponse
        do {
            decoded = try JSONDecoder().decode(SendMessageResponse.self, from: data)
        } catch {
            throw IntegrationError.decodingError("Failed to decode Feishu IM response: \(error.localizedDescription)")
        }

        guard decoded.code == 0 else {
            throw IntegrationError.apiError(code: decoded.code, message: decoded.msg)
        }
    }
}

private struct TextMessageContent: Encodable {
    let text: String
}

private struct SendMessageRequest: Encodable {
    let receiveID: String
    let msgType: String
    let content: String
    let uuid: String

    enum CodingKeys: String, CodingKey {
        case receiveID = "receive_id"
        case msgType = "msg_type"
        case content
        case uuid
    }
}

private struct SendMessageResponse: Decodable {
    let code: Int
    let msg: String
}
