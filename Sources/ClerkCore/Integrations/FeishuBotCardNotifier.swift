import Foundation

public final class FeishuBotCardNotifier: Notifier, Sendable {
    public let id = "feishu_bot_card"
    public let displayName = "飞书机器人卡片"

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
        let cardPayload = buildInteractiveCard(artifact: artifact, feishuDocURL: feishuDocURL)
        let cardJSONString = try encodeCardJSONString(cardPayload)

        try await sendCardMessage(content: cardJSONString, uuid: UUID().uuidString)
    }

    public func sendTest() async throws {
        try await validateConfig()

        let testArtifact = MeetingArtifact(
            recordingID: "test-\(UUID().uuidString)",
            title: "Clerk 飞书通知测试",
            category: .personalNote,
            recordedAt: Date(),
            duration: 65,
            summary: "这是一条来自 Clerk（书记员）的测试通知卡片，说明飞书机器人推送配置已生效。",
            actionItems: [
                ActionItem(description: "确认飞书应用凭证与接收目标配置无误", owner: "Clerk", due: nil),
            ],
            decisions: [],
            keyTopics: ["测试"],
            cleanedTranscript: [],
            rawTranscript: []
        )

        let cardPayload = buildInteractiveCard(artifact: testArtifact, feishuDocURL: nil)
        let cardJSONString = try encodeCardJSONString(cardPayload)
        try await sendCardMessage(content: cardJSONString, uuid: UUID().uuidString)
    }

    public func buildInteractiveCard(
        artifact: MeetingArtifact,
        feishuDocURL: String?
    ) -> [String: AnySendable] {
        Self.makeInteractiveCard(artifact: artifact, feishuDocURL: feishuDocURL)
    }

    public static func makeInteractiveCard(
        artifact: MeetingArtifact,
        feishuDocURL: String?
    ) -> [String: AnySendable] {
        let durationText = LocalMarkdownArchive.formatDuration(artifact.duration)
        let headerTitle = "\(artifact.title)（\(durationText)）"

        var elements: [AnySendable] = []

        let summaryText = artifact.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let clippedSummary = summaryText.count > 600
            ? String(summaryText.prefix(600)) + "…"
            : (summaryText.isEmpty ? "（无摘要）" : summaryText)

        elements.append(.object([
            "tag": .string("div"),
            "text": .object([
                "tag": .string("lark_md"),
                "content": .string("**核心摘要**\n\(clippedSummary)"),
            ]),
        ]))

        if !artifact.actionItems.isEmpty {
            let topItems = artifact.actionItems.prefix(5)
            let itemLines = topItems.map { item -> String in
                var meta: [String] = []
                if let owner = item.owner, !owner.isEmpty { meta.append("@\(owner)") }
                if let due = item.due, !due.isEmpty { meta.append(due) }
                let suffix = meta.isEmpty ? "" : "（\(meta.joined(separator: " · "))）"
                return "• \(item.description)\(suffix)"
            }
            var todoContent = "**待办事项**\n\(itemLines.joined(separator: "\n"))"
            if artifact.actionItems.count > 5 {
                todoContent += "\n*（共 \(artifact.actionItems.count) 项，其余请在文档中查看）*"
            }
            elements.append(.object([
                "tag": .string("hr"),
            ]))
            elements.append(.object([
                "tag": .string("div"),
                "text": .object([
                    "tag": .string("lark_md"),
                    "content": .string(todoContent),
                ]),
            ]))
        }

        if let feishuDocURL, !feishuDocURL.isEmpty {
            elements.append(.object([
                "tag": .string("action"),
                "actions": .array([
                    .object([
                        "tag": .string("button"),
                        "text": .object([
                            "tag": .string("plain_text"),
                            "content": .string("打开飞书文档"),
                        ]),
                        "type": .string("primary"),
                        "url": .string(feishuDocURL),
                    ]),
                ]),
            ]))
        }

        return [
            "config": .object([
                "wide_screen_mode": .bool(true),
            ]),
            "header": .object([
                "template": .string("blue"),
                "title": .object([
                    "tag": .string("plain_text"),
                    "content": .string(headerTitle),
                ]),
            ]),
            "elements": .array(elements),
        ]
    }

    private func encodeCardJSONString(_ card: [String: AnySendable]) throws -> String {
        let data = try JSONEncoder().encode(card)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw IntegrationError.decodingError("Failed to encode interactive card JSON")
        }
        return jsonString
    }

    private func sendCardMessage(content: String, uuid: String) async throws {
        let token = try await authClient.tenantAccessToken()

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
                msgType: "interactive",
                content: content,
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
