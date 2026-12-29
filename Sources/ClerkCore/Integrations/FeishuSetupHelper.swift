import Foundation

public struct FeishuResolvedUser: Sendable, Equatable {
    public let openID: String
    public let identifier: String

    public init(openID: String, identifier: String) {
        self.openID = openID
        self.identifier = identifier
    }
}

public struct FeishuChatSummary: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct FeishuSetupFolderResult: Sendable, Equatable {
    public let folderToken: String
    public let folderName: String
    public let folderURL: String
    public let createdNew: Bool
    public let sharedWithTarget: Bool
    public let shareWarning: String?

    public init(
        folderToken: String,
        folderName: String = FeishuSetupHelper.defaultArchiveFolderName,
        folderURL: String,
        createdNew: Bool,
        sharedWithTarget: Bool,
        shareWarning: String? = nil
    ) {
        self.folderToken = folderToken
        self.folderName = folderName
        self.folderURL = folderURL
        self.createdNew = createdNew
        self.sharedWithTarget = sharedWithTarget
        self.shareWarning = shareWarning
    }
}

public enum FeishuArchiveTarget: Sendable, Equatable {
    case driveFolder(token: String, webBaseURL: URL?)
    case wikiNode(nodeToken: String, webBaseURL: URL?)
}

public enum FeishuArchiveTargetParseResult: Sendable, Equatable {
    case empty
    case valid(FeishuArchiveTarget)
    case invalid(String)
}

public final class FeishuSetupHelper: Sendable {
    public static let openPlatformURL = URL(string: "https://open.feishu.cn/app")!
    public static let defaultArchiveFolderName = "Clerk 归档"
    // Retain the legacy Chinese folder name purely so existing users don't get duplicate archive folders.
    public static let legacyArchiveFolderNames = ["书记员归档"]

    public static let requiredPermissionsJSON = """
    {
      "scopes": {
        "tenant": [
          "drive:drive",
          "docx:document",
          "im:message",
          "im:message:send_as_bot",
          "im:chat:readonly",
          "contact:user.id:readonly",
          "wiki:wiki"
        ],
        "user": []
      }
    }
    """

    public static func parseArchiveTarget(from input: String) -> FeishuArchiveTargetParseResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let lowercased = trimmed.lowercased()
        let looksLikeURL = trimmed.contains("://")
            || lowercased.contains(".feishu.cn/")
            || lowercased.contains(".larksuite.com/")
            || lowercased.hasPrefix("feishu.cn/")
            || lowercased.hasPrefix("larksuite.com/")

        if looksLikeURL {
            let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            guard let url = URL(string: candidate) else {
                return .invalid("链接格式无效，请粘贴飞书云盘文件夹链接（/drive/folder/...）或知识库节点链接（/wiki/...）")
            }

            let webBaseURL: URL?
            if let scheme = url.scheme, !scheme.isEmpty, let host = url.host, !host.isEmpty {
                var baseComponents = URLComponents()
                baseComponents.scheme = scheme
                baseComponents.host = host
                baseComponents.port = url.port
                webBaseURL = baseComponents.url
            } else {
                webBaseURL = nil
            }

            let segments = url.pathComponents.filter { $0 != "/" }
            if let folderIndex = segments.firstIndex(of: "folder"),
               folderIndex + 1 < segments.count {
                let token = segments[folderIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty {
                    return .valid(.driveFolder(token: token, webBaseURL: webBaseURL))
                }
            }

            if let wikiIndex = segments.firstIndex(of: "wiki"),
               wikiIndex + 1 < segments.count {
                let nextSegment = segments[wikiIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                let nextLower = nextSegment.lowercased()
                if nextLower == "space" || nextLower == "settings" {
                    return .invalid("请粘贴具体的飞书知识库节点链接（形如 https://xxx.feishu.cn/wiki/节点Token），而非知识空间或设置页链接")
                }
                if !nextSegment.isEmpty {
                    return .valid(.wikiNode(nodeToken: nextSegment, webBaseURL: webBaseURL))
                }
            }

            if segments.contains("docx") || segments.contains("docs") {
                return .invalid("不支持普通飞书云文档链接，请粘贴飞书云盘文件夹链接（/drive/folder/...）或知识库节点链接（/wiki/...）")
            }

            return .invalid("无法识别该飞书链接，请粘贴飞书云盘文件夹链接（/drive/folder/...）或知识库节点链接（/wiki/...）")
        }

        if trimmed.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "?" || $0 == "#" }) {
            return .invalid("目录标识格式不正确，请粘贴飞书云盘文件夹链接、知识库节点链接或纯 folder_token")
        }

        return .valid(.driveFolder(token: trimmed, webBaseURL: nil))
    }

    public static func normalizeArchiveTargetInput(_ input: String) -> String {
        switch parseArchiveTarget(from: input) {
        case .empty:
            return ""
        case let .valid(.driveFolder(token, _)):
            return token
        case let .valid(.wikiNode(nodeToken, webBaseURL)):
            let base = (webBaseURL?.absoluteString ?? "https://feishu.cn").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return "\(base)/wiki/\(nodeToken)"
        case .invalid:
            return input.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func extractFolderToken(from input: String) -> String {
        normalizeArchiveTargetInput(input)
    }

    public static func normalizeMobile(_ raw: String) -> String {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        if cleaned.count == 11, cleaned.hasPrefix("1"), cleaned.allSatisfy(\.isNumber) {
            return "+86\(cleaned)"
        }
        return cleaned
    }

    public let authClient: FeishuAuthClient
    public let baseURL: URL
    public let docWebBaseURL: URL
    private let session: URLSession

    public init(
        authClient: FeishuAuthClient,
        baseURL: URL = URL(string: "https://open.feishu.cn")!,
        docWebBaseURL: URL = URL(string: "https://feishu.cn")!,
        session: URLSession = .shared
    ) {
        self.authClient = authClient
        self.baseURL = baseURL
        self.docWebBaseURL = docWebBaseURL
        self.session = session
    }

    public func verifyCredentials() async throws {
        await authClient.invalidateToken()
        _ = try await authClient.tenantAccessToken()
    }

    public func lookupUserOpenID(identifier: String) async throws -> FeishuResolvedUser {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw IntegrationError.invalidConfiguration("请输入飞书绑定的手机号或邮箱")
        }

        var components = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/contact/v3/users/batch_get_id"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "user_id_type", value: "open_id")]

        let body: BatchGetIDRequest
        if trimmed.contains("@") {
            body = BatchGetIDRequest(emails: [trimmed], mobiles: nil, includeResigned: false)
        } else {
            body = BatchGetIDRequest(emails: nil, mobiles: [Self.normalizeMobile(trimmed)], includeResigned: false)
        }

        let response: BatchGetIDResponse = try await sendRequest(
            url: components.url!,
            method: "POST",
            body: body
        )

        if let match = response.data?.userList.first,
           let openID = (match.openID ?? match.userID)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !openID.isEmpty {
            return FeishuResolvedUser(openID: openID, identifier: trimmed)
        }

        throw IntegrationError.apiError(
            code: -1,
            message: "未找到对应飞书用户，请确认手机号/邮箱正确，且应用已开通 contact:user.id:readonly 权限并在可用范围内。"
        )
    }

    public func listBotChats() async throws -> [FeishuChatSummary] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/im/v1/chats"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "page_size", value: "50")]

        let response: ListChatsResponse = try await sendRequest(
            url: components.url!,
            method: "GET"
        )
        let items = response.data?.items ?? []
        return items.compactMap { item in
            let id = item.chatID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return FeishuChatSummary(id: id, name: (name?.isEmpty == false ? name! : id))
        }
    }

    public func setupArchiveFolder(
        folderName: String = FeishuSetupHelper.defaultArchiveFolderName,
        fallbackFolderNames: [String] = FeishuSetupHelper.legacyArchiveFolderNames,
        shareWithReceiveID: String? = nil,
        receiveIDType: FeishuReceiveIDType = .openID
    ) async throws -> FeishuSetupFolderResult {
        let rootMetaURL = baseURL.appendingPathComponent("open-apis/drive/explorer/v2/root_folder/meta")
        let rootMeta: RootFolderMetaResponse = try await sendRequest(url: rootMetaURL, method: "GET")
        guard let rootToken = rootMeta.data?.token, !rootToken.isEmpty else {
            throw IntegrationError.emptyResponse("无法获取应用云盘根目录 token")
        }

        var listComponents = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/drive/v1/files"),
            resolvingAgainstBaseURL: false
        )!
        listComponents.queryItems = [
            URLQueryItem(name: "folder_token", value: rootToken),
            URLQueryItem(name: "page_size", value: "200"),
        ]
        let filesResponse: SetupDriveListFilesResponse = try await sendRequest(
            url: listComponents.url!,
            method: "GET"
        )

        let folderToken: String
        let resolvedFolderName: String
        let createdNew: Bool
        let files = filesResponse.data?.files ?? []
        if let existing = files.first(where: { $0.type == "folder" && $0.name == folderName }) {
            folderToken = existing.token
            resolvedFolderName = existing.name
            createdNew = false
        } else if let legacy = fallbackFolderNames.lazy.compactMap({ name in
            files.first(where: { $0.type == "folder" && $0.name == name })
        }).first {
            folderToken = legacy.token
            resolvedFolderName = legacy.name
            createdNew = false
        } else {
            let createURL = baseURL.appendingPathComponent("open-apis/drive/v1/files/create_folder")
            let created: SetupCreateFolderResponse = try await sendRequest(
                url: createURL,
                method: "POST",
                body: SetupCreateFolderRequest(name: folderName, folderToken: rootToken)
            )
            guard let newToken = created.data?.token, !newToken.isEmpty else {
                throw IntegrationError.emptyResponse("创建飞书归档文件夹返回空 token")
            }
            folderToken = newToken
            resolvedFolderName = folderName
            createdNew = true
        }

        var sharedWithTarget = false
        var shareWarning: String?
        if let target = shareWithReceiveID?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            do {
                try await grantFolderAccess(
                    folderToken: folderToken,
                    receiveID: target,
                    receiveIDType: receiveIDType
                )
                sharedWithTarget = true
            } catch {
                shareWarning = error.localizedDescription
            }
        }

        let folderURL = docWebBaseURL.appendingPathComponent("drive/folder/\(folderToken)").absoluteString
        return FeishuSetupFolderResult(
            folderToken: folderToken,
            folderName: resolvedFolderName,
            folderURL: folderURL,
            createdNew: createdNew,
            sharedWithTarget: sharedWithTarget,
            shareWarning: shareWarning
        )
    }

    private func grantFolderAccess(
        folderToken: String,
        receiveID: String,
        receiveIDType: FeishuReceiveIDType
    ) async throws {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/drive/v1/permissions/\(folderToken)/members"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "type", value: "folder"),
            URLQueryItem(name: "need_notification", value: "true"),
        ]

        let memberType = receiveIDType == .openID ? "openid" : "openchat"
        let entityType = receiveIDType == .openID ? "user" : "chat"
        let requestBody = AddPermissionMemberRequest(
            memberType: memberType,
            memberID: receiveID,
            perm: "full_access",
            type: entityType,
            permType: "container"
        )
        let _: AddPermissionMemberResponse = try await sendRequest(
            url: components.url!,
            method: "POST",
            body: requestBody
        )
    }

    private func sendRequest<Response: Decodable & SetupFeishuAPIResponse>(
        url: URL,
        method: String
    ) async throws -> Response {
        let token = try await authClient.tenantAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await executeRequest(request)
    }

    private func sendRequest<Body: Encodable, Response: Decodable & SetupFeishuAPIResponse>(
        url: URL,
        method: String,
        body: Body
    ) async throws -> Response {
        let token = try await authClient.tenantAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await executeRequest(request)
    }

    private func executeRequest<Response: Decodable & SetupFeishuAPIResponse>(
        _ request: URLRequest
    ) async throws -> Response {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw IntegrationError.networkError("Non-HTTP response from Feishu API")
        }
        guard (200 ..< 300).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw IntegrationError.httpError(statusCode: httpResponse.statusCode, body: body)
        }
        let decoded: Response
        do {
            decoded = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw IntegrationError.decodingError("Feishu API decode failed: \(error.localizedDescription)")
        }
        guard decoded.code == 0 else {
            throw IntegrationError.apiError(code: decoded.code, message: decoded.msg)
        }
        return decoded
    }
}

private protocol SetupFeishuAPIResponse {
    var code: Int { get }
    var msg: String { get }
}

private struct BatchGetIDRequest: Encodable {
    let emails: [String]?
    let mobiles: [String]?
    let includeResigned: Bool

    enum CodingKeys: String, CodingKey {
        case emails
        case mobiles
        case includeResigned = "include_resigned"
    }
}

private struct BatchGetIDResponse: Decodable, SetupFeishuAPIResponse {
    struct DataPayload: Decodable {
        struct UserItem: Decodable {
            let userID: String?
            let openID: String?

            enum CodingKeys: String, CodingKey {
                case userID = "user_id"
                case openID = "open_id"
            }
        }
        let userList: [UserItem]

        enum CodingKeys: String, CodingKey {
            case userList = "user_list"
        }
    }

    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct ListChatsResponse: Decodable, SetupFeishuAPIResponse {
    struct DataPayload: Decodable {
        struct ChatItem: Decodable {
            let chatID: String
            let name: String?

            enum CodingKeys: String, CodingKey {
                case chatID = "chat_id"
                case name
            }
        }
        let items: [ChatItem]
    }

    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct RootFolderMetaResponse: Decodable, SetupFeishuAPIResponse {
    struct DataPayload: Decodable {
        let token: String?
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct SetupDriveListFilesResponse: Decodable, SetupFeishuAPIResponse {
    struct DataPayload: Decodable {
        struct FileItem: Decodable {
            let token: String
            let name: String
            let type: String
        }
        let files: [FileItem]
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct SetupCreateFolderRequest: Encodable {
    let name: String
    let folderToken: String

    enum CodingKeys: String, CodingKey {
        case name
        case folderToken = "folder_token"
    }
}

private struct SetupCreateFolderResponse: Decodable, SetupFeishuAPIResponse {
    struct DataPayload: Decodable {
        let token: String?
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct AddPermissionMemberRequest: Encodable {
    let memberType: String
    let memberID: String
    let perm: String
    let type: String
    let permType: String

    enum CodingKeys: String, CodingKey {
        case memberType = "member_type"
        case memberID = "member_id"
        case perm
        case type
        case permType = "perm_type"
    }
}

private struct AddPermissionMemberResponse: Decodable, SetupFeishuAPIResponse {
    let code: Int
    let msg: String
}
