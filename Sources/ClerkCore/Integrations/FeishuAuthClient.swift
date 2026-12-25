import Foundation

public actor FeishuAuthClient {
    public let appID: String
    public let appSecret: String
    public let baseURL: URL
    private let session: URLSession
    private let refreshMarginSeconds: TimeInterval
    private let nowProvider: @Sendable () -> Date

    private var cachedToken: String?
    private var expiresAt: Date?

    public init(
        appID: String,
        appSecret: String,
        baseURL: URL = URL(string: "https://open.feishu.cn")!,
        session: URLSession = .shared,
        refreshMarginSeconds: TimeInterval = 300,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.appID = appID
        self.appSecret = appSecret
        self.baseURL = baseURL
        self.session = session
        self.refreshMarginSeconds = max(0, refreshMarginSeconds)
        self.nowProvider = nowProvider
    }

    public func tenantAccessToken() async throws -> String {
        let now = nowProvider()
        if let token = cachedToken,
           let expiresAt,
           now < expiresAt.addingTimeInterval(-refreshMarginSeconds) {
            return token
        }

        let trimmedID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedSecret.isEmpty else {
            throw IntegrationError.invalidConfiguration("Feishu App ID or App Secret is empty")
        }

        let endpoint = baseURL.appendingPathComponent("open-apis/auth/v3/tenant_access_token/internal")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TokenRequest(appID: trimmedID, appSecret: trimmedSecret))

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw IntegrationError.networkError("Non-HTTP response from Feishu auth endpoint")
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw IntegrationError.httpError(statusCode: httpResponse.statusCode, body: body)
        }

        let decoded: TokenResponse
        do {
            decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw IntegrationError.decodingError("Failed to decode Feishu token response: \(error.localizedDescription)")
        }

        guard decoded.code == 0 else {
            throw IntegrationError.apiError(code: decoded.code, message: decoded.msg)
        }
        guard let token = decoded.tenantAccessToken, !token.isEmpty else {
            throw IntegrationError.emptyResponse("Feishu tenant_access_token is empty")
        }

        let ttl = TimeInterval(max(0, decoded.expire ?? 7200))
        cachedToken = token
        expiresAt = nowProvider().addingTimeInterval(ttl)
        return token
    }

    public func invalidateToken() {
        cachedToken = nil
        expiresAt = nil
    }
}

private struct TokenRequest: Encodable {
    let appID: String
    let appSecret: String

    enum CodingKeys: String, CodingKey {
        case appID = "app_id"
        case appSecret = "app_secret"
    }
}

private struct TokenResponse: Decodable {
    let code: Int
    let msg: String
    let tenantAccessToken: String?
    let expire: Int?

    enum CodingKeys: String, CodingKey {
        case code
        case msg
        case tenantAccessToken = "tenant_access_token"
        case expire
    }
}
