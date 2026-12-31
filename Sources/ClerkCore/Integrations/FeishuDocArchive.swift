import Foundation

public final class FeishuDocArchive: ArchiveTarget, Sendable {
    public let id = "feishu_doc"
    public let displayName = "飞书云文档"
    public var requiresAISummary: Bool { true }

    public let authClient: FeishuAuthClient
    public let rootFolderToken: String
    public let baseURL: URL
    public let docWebBaseURL: URL
    private let session: URLSession
    private let timeZone: TimeZone
    private let maxBlocksPerBatch: Int
    private let rateLimitRetryDelaySeconds: Double
    private let cacheLookup: (@Sendable (String) async -> String?)?
    private let cacheStore: (@Sendable (String, String) async -> Void)?

    public init(
        authClient: FeishuAuthClient,
        rootFolderToken: String,
        baseURL: URL = URL(string: "https://open.feishu.cn")!,
        docWebBaseURL: URL = URL(string: "https://feishu.cn")!,
        session: URLSession = .shared,
        timeZone: TimeZone = .current,
        maxBlocksPerBatch: Int = 50,
        rateLimitRetryDelaySeconds: Double = 0.4,
        cacheLookup: (@Sendable (String) async -> String?)? = nil,
        cacheStore: (@Sendable (String, String) async -> Void)? = nil
    ) {
        self.authClient = authClient
        self.rootFolderToken = rootFolderToken
        self.baseURL = baseURL
        self.docWebBaseURL = docWebBaseURL
        self.session = session
        self.timeZone = timeZone
        self.maxBlocksPerBatch = max(1, min(50, maxBlocksPerBatch))
        self.rateLimitRetryDelaySeconds = max(0, rateLimitRetryDelaySeconds)
        self.cacheLookup = cacheLookup
        self.cacheStore = cacheStore
    }

    public func validateConfig() async throws {
        _ = try resolvedArchiveTarget()
        _ = try await authClient.tenantAccessToken()
    }

    private func resolvedArchiveTarget() throws -> FeishuArchiveTarget {
        switch FeishuSetupHelper.parseArchiveTarget(from: rootFolderToken) {
        case .empty:
            throw IntegrationError.invalidConfiguration("飞书归档目录未配置，请一键创建目录或粘贴云盘文件夹 / 知识库节点链接")
        case let .invalid(reason):
            throw IntegrationError.invalidConfiguration(reason)
        case let .valid(target):
            return target
        }
    }

    public func archive(artifact: MeetingArtifact) async throws -> ArchiveRecord {
        guard artifact.hasAISummary else {
            throw IntegrationError.invalidConfiguration("该录音暂无 AI 会议总结，请先完成 AI 总结后再推送到飞书")
        }
        let target = try resolvedArchiveTarget()
        _ = try await authClient.tenantAccessToken()

        let monthName = formatDate(artifact.recordedAt, format: "yyyy-MM")
        let docTitle = RecordingTitleHelper.preferredDocumentTitle(
            summaryTitle: artifact.title,
            sourceTitle: artifact.sourceTitle,
            recordedAt: artifact.recordedAt,
            timeZone: timeZone
        )

        switch target {
        case let .driveFolder(folderToken, parsedWebBaseURL):
            let monthFolderToken = try await resolveOrCreateMonthFolder(
                monthName: monthName,
                rootFolderToken: folderToken
            )
            let documentID = try await createDocument(folderToken: monthFolderToken, title: docTitle)
            try await writeArtifactBlocks(documentID: documentID, artifact: artifact)
            let effectiveWebBase = parsedWebBaseURL ?? docWebBaseURL
            let docURL = effectiveWebBase.appendingPathComponent("docx/\(documentID)").absoluteString
            return ArchiveRecord(
                targetID: id,
                title: docTitle,
                location: docURL,
                externalID: documentID
            )

        case let .wikiNode(rootNodeToken, parsedWebBaseURL):
            let (spaceID, monthNodeToken) = try await resolveOrCreateWikiMonthNode(
                rootNodeToken: rootNodeToken,
                monthName: monthName
            )
            let createdNode = try await createWikiNode(
                spaceID: spaceID,
                parentNodeToken: monthNodeToken,
                title: docTitle
            )
            guard !createdNode.objToken.isEmpty, !createdNode.nodeToken.isEmpty else {
                throw IntegrationError.emptyResponse("创建飞书知识库文档节点返回空 token")
            }
            try await writeArtifactBlocks(documentID: createdNode.objToken, artifact: artifact)
            let effectiveWebBase = parsedWebBaseURL ?? docWebBaseURL
            let docURL = effectiveWebBase.appendingPathComponent("wiki/\(createdNode.nodeToken)").absoluteString
            return ArchiveRecord(
                targetID: id,
                title: docTitle,
                location: docURL,
                externalID: createdNode.objToken
            )
        }
    }

    private func resolveOrCreateMonthFolder(monthName: String, rootFolderToken: String) async throws -> String {
        let trimmedRoot = rootFolderToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "feishu_month_folder:\(trimmedRoot):\(monthName)"

        if let cached = await cacheLookup?(cacheKey), !cached.isEmpty {
            return cached
        }

        if let existing = try await findSubfolder(named: monthName, in: trimmedRoot) {
            await cacheStore?(cacheKey, existing)
            return existing
        }

        let created = try await createSubfolder(named: monthName, in: trimmedRoot)
        await cacheStore?(cacheKey, created)
        return created
    }

    private func resolveOrCreateWikiMonthNode(
        rootNodeToken: String,
        monthName: String
    ) async throws -> (spaceID: String, monthNodeToken: String) {
        let trimmedRoot = rootNodeToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cacheKey = "feishu_wiki_month_node:\(trimmedRoot):\(monthName)"

        if let cached = await cacheLookup?(cacheKey) {
            let parts = cached.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
                return (spaceID: parts[0], monthNodeToken: parts[1])
            }
        }

        let rootNode = try await getWikiNode(token: trimmedRoot)
        let spaceID = rootNode.spaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spaceID.isEmpty else {
            throw IntegrationError.emptyResponse("获取飞书知识库节点返回空 space_id")
        }
        let parentNodeToken = rootNode.nodeToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? trimmedRoot
            : rootNode.nodeToken.trimmingCharacters(in: .whitespacesAndNewlines)

        let monthNodeToken: String
        if let existing = try await findWikiChildNode(
            named: monthName,
            spaceID: spaceID,
            parentNodeToken: parentNodeToken
        ) {
            monthNodeToken = existing
        } else {
            let created = try await createWikiNode(
                spaceID: spaceID,
                parentNodeToken: parentNodeToken,
                title: monthName
            )
            guard !created.nodeToken.isEmpty else {
                throw IntegrationError.emptyResponse("创建飞书知识库月份节点返回空 node_token")
            }
            monthNodeToken = created.nodeToken
        }

        await cacheStore?(cacheKey, "\(spaceID)|\(monthNodeToken)")
        return (spaceID: spaceID, monthNodeToken: monthNodeToken)
    }

    private func getWikiNode(token: String) async throws -> WikiNodePayload {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("open-apis/wiki/v2/spaces/get_node"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        let response: WikiGetNodeResponse = try await sendFeishuRequest(
            url: components.url!,
            method: "GET"
        )
        guard let node = response.data?.node else {
            throw IntegrationError.emptyResponse("获取飞书知识库节点信息返回空 node")
        }
        return node
    }

    private func findWikiChildNode(
        named name: String,
        spaceID: String,
        parentNodeToken: String
    ) async throws -> String? {
        var pageToken: String?
        var seenPageTokens: Set<String> = []
        var fallbackMatch: String?

        repeat {
            var components = URLComponents(
                url: baseURL.appendingPathComponent("open-apis/wiki/v2/spaces/\(spaceID)/nodes"),
                resolvingAgainstBaseURL: false
            )!
            var queryItems = [
                URLQueryItem(name: "parent_node_token", value: parentNodeToken),
                URLQueryItem(name: "page_size", value: "50"),
            ]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "page_token", value: pageToken))
            }
            components.queryItems = queryItems

            let response: WikiListNodesResponse = try await sendFeishuRequest(
                url: components.url!,
                method: "GET"
            )
            let items = response.data?.items ?? []
            if let docxMatch = items.first(where: { $0.title == name && $0.objType == "docx" && !$0.nodeToken.isEmpty }) {
                return docxMatch.nodeToken
            }
            if fallbackMatch == nil,
               let anyMatch = items.first(where: { $0.title == name && !$0.nodeToken.isEmpty }) {
                fallbackMatch = anyMatch.nodeToken
            }

            if response.data?.hasMore == true,
               let next = response.data?.pageToken?.trimmingCharacters(in: .whitespacesAndNewlines),
               !next.isEmpty,
               seenPageTokens.insert(next).inserted {
                pageToken = next
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        return fallbackMatch
    }

    private func createWikiNode(
        spaceID: String,
        parentNodeToken: String,
        title: String
    ) async throws -> WikiNodePayload {
        let endpoint = baseURL.appendingPathComponent("open-apis/wiki/v2/spaces/\(spaceID)/nodes")
        let body = CreateWikiNodeRequest(
            objType: "docx",
            nodeType: "origin",
            parentNodeToken: parentNodeToken,
            title: title
        )
        let response: WikiCreateNodeResponse = try await sendFeishuRequest(
            url: endpoint,
            method: "POST",
            body: body
        )
        guard let node = response.data?.node else {
            throw IntegrationError.emptyResponse("创建飞书知识库节点返回空 node")
        }
        return node
    }

    private func findSubfolder(named name: String, in parentToken: String) async throws -> String? {
        var pageToken: String?
        repeat {
            var components = URLComponents(
                url: baseURL.appendingPathComponent("open-apis/drive/v1/files"),
                resolvingAgainstBaseURL: false
            )!
            var queryItems = [
                URLQueryItem(name: "folder_token", value: parentToken),
                URLQueryItem(name: "page_size", value: "200"),
            ]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "page_token", value: pageToken))
            }
            components.queryItems = queryItems

            let response: DriveListFilesResponse = try await sendFeishuRequest(
                url: components.url!,
                method: "GET"
            )
            if let match = response.data?.files.first(where: { $0.type == "folder" && $0.name == name }) {
                return match.token
            }
            if response.data?.hasMore == true {
                pageToken = response.data?.nextPageToken
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        return nil
    }

    private func createSubfolder(named name: String, in parentToken: String) async throws -> String {
        let endpoint = baseURL.appendingPathComponent("open-apis/drive/v1/files/create_folder")
        let body = CreateFolderRequest(name: name, folderToken: parentToken)
        let response: CreateFolderResponse = try await sendFeishuRequest(
            url: endpoint,
            method: "POST",
            body: body
        )
        guard let token = response.data?.token, !token.isEmpty else {
            throw IntegrationError.emptyResponse("Feishu create_folder returned empty token")
        }
        return token
    }

    private func createDocument(folderToken: String, title: String) async throws -> String {
        let endpoint = baseURL.appendingPathComponent("open-apis/docx/v1/documents")
        let body = CreateDocumentRequest(folderToken: folderToken, title: title)
        let response: CreateDocumentResponse = try await sendFeishuRequest(
            url: endpoint,
            method: "POST",
            body: body
        )
        guard let docID = response.data?.document.documentID, !docID.isEmpty else {
            throw IntegrationError.emptyResponse("Feishu create document returned empty document_id")
        }
        return docID
    }

    private func writeArtifactBlocks(documentID: String, artifact: MeetingArtifact) async throws {
        let document = MeetingSummaryDocumentBuilder.build(artifact: artifact, timeZone: timeZone)
        let nodes = FeishuDocxRenderer().render(document)
        try await writeNodes(nodes, documentID: documentID, parentBlockID: documentID)
    }

    private func writeNodes(
        _ nodes: [FeishuDocxNode],
        documentID: String,
        parentBlockID: String
    ) async throws {
        var leafBuffer: [FeishuDocxBlock] = []

        func flushLeafBuffer() async throws {
            guard !leafBuffer.isEmpty else { return }
            var startIndex = 0
            while startIndex < leafBuffer.count {
                let endIndex = min(startIndex + maxBlocksPerBatch, leafBuffer.count)
                let batch = Array(leafBuffer[startIndex ..< endIndex])
                _ = try await appendChildren(
                    documentID: documentID,
                    parentBlockID: parentBlockID,
                    blocks: batch
                )
                startIndex = endIndex
            }
            leafBuffer.removeAll(keepingCapacity: true)
        }

        for node in nodes {
            switch node {
            case let .leaf(block):
                leafBuffer.append(block)
                if leafBuffer.count >= maxBlocksPerBatch {
                    try await flushLeafBuffer()
                }

            case let .container(block, children):
                try await flushLeafBuffer()
                let created = try await appendChildren(
                    documentID: documentID,
                    parentBlockID: parentBlockID,
                    blocks: [block]
                )
                if let createdBlockID = created.first?.blockID, !createdBlockID.isEmpty, !children.isEmpty {
                    try await writeNodes(children, documentID: documentID, parentBlockID: createdBlockID)
                    if (block.blockType == 19 || block.blockType == 34),
                       let defaultChildCount = created.first?.children?.count,
                       defaultChildCount > 0 {
                        // Feishu auto-inserts a default empty text block inside Callout/Quote containers.
                        // Delete it only AFTER real child blocks have been appended so the container is never empty.
                        try? await deleteChildrenRange(
                            documentID: documentID,
                            parentBlockID: createdBlockID,
                            startIndex: 0,
                            endIndex: defaultChildCount
                        )
                    }
                }

            case let .table(headers, rows):
                try await flushLeafBuffer()
                let allRows: [(cells: [[FeishuDocxBlock.TextElement]], isHeader: Bool)] =
                    (headers.isEmpty ? [] : [(headers, true)]) + rows.map { ($0, false) }
                guard let firstRow = allRows.first else { continue }
                let rowSize = allRows.count
                let colSize = max(firstRow.cells.count, allRows.map(\.cells.count).max() ?? 0)
                guard rowSize > 0, colSize > 0 else { continue }

                let tableBlock = FeishuDocxBlock.table(
                    rowSize: rowSize,
                    columnSize: colSize,
                    headerRow: !headers.isEmpty
                )
                let created = try await appendChildren(
                    documentID: documentID,
                    parentBlockID: parentBlockID,
                    blocks: [tableBlock]
                )
                guard let cellIDs = created.first?.table?.cells, !cellIDs.isEmpty else {
                    continue
                }
                for (rIdx, row) in allRows.enumerated() {
                    for cIdx in 0 ..< colSize {
                        let flatIndex = rIdx * colSize + cIdx
                        guard flatIndex < cellIDs.count else { break }
                        let cellID = cellIDs[flatIndex]
                        let rawElements = cIdx < row.cells.count ? row.cells[cIdx] : []
                        let cellElements: [FeishuDocxBlock.TextElement]
                        if row.isHeader {
                            cellElements = rawElements.map { $0.withBold() }
                        } else {
                            cellElements = rawElements
                        }
                        let block: FeishuDocxBlock = cellElements.isEmpty
                            ? .text("")
                            : .text(elements: cellElements)
                        _ = try await appendChildren(
                            documentID: documentID,
                            parentBlockID: cellID,
                            blocks: [block]
                        )
                    }
                }
            }
        }

        try await flushLeafBuffer()
    }

    private func appendChildren(
        documentID: String,
        parentBlockID: String,
        blocks: [FeishuDocxBlock]
    ) async throws -> [AppendBlocksResponse.DataPayload.CreatedBlock] {
        guard !blocks.isEmpty else { return [] }
        let endpoint = baseURL.appendingPathComponent(
            "open-apis/docx/v1/documents/\(documentID)/blocks/\(parentBlockID)/children"
        )
        let response: AppendBlocksResponse = try await sendFeishuRequest(
            url: endpoint,
            method: "POST",
            body: AppendBlocksRequest(children: blocks)
        )
        return response.data?.children ?? []
    }

    private func deleteChildrenRange(
        documentID: String,
        parentBlockID: String,
        startIndex: Int,
        endIndex: Int
    ) async throws {
        var components = URLComponents(
            url: baseURL.appendingPathComponent(
                "open-apis/docx/v1/documents/\(documentID)/blocks/\(parentBlockID)/children/batch_delete"
            ),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "document_revision_id", value: "-1")]
        let _: BatchDeleteChildrenResponse = try await sendFeishuRequest(
            url: components.url!,
            method: "DELETE",
            body: BatchDeleteChildrenRequest(startIndex: startIndex, endIndex: endIndex)
        )
    }

    func buildBodyBlocks(artifact: MeetingArtifact) -> [FeishuDocxBlock] {
        let document = MeetingSummaryDocumentBuilder.build(artifact: artifact, timeZone: timeZone)
        let nodes = FeishuDocxRenderer().render(document)
        var flattened: [FeishuDocxBlock] = []
        func flatten(_ list: [FeishuDocxNode]) {
            for node in list {
                switch node {
                case let .leaf(block):
                    flattened.append(block)
                case let .container(block, children):
                    flattened.append(block)
                    flatten(children)
                case let .table(headers, rows):
                    let rowSize = (headers.isEmpty ? 0 : 1) + rows.count
                    let colSize = max(headers.count, rows.map(\.count).max() ?? 0)
                    flattened.append(.table(rowSize: rowSize, columnSize: colSize, headerRow: !headers.isEmpty))
                }
            }
        }
        flatten(nodes)
        return flattened
    }

    private func sendFeishuRequest<Response: Decodable & FeishuAPIResponse>(
        url: URL,
        method: String
    ) async throws -> Response {
        let token = try await authClient.tenantAccessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await executeFeishuRequest(request)
    }

    private func sendFeishuRequest<Body: Encodable, Response: Decodable & FeishuAPIResponse>(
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
        return try await executeFeishuRequest(request)
    }

    private func executeFeishuRequest<Response: Decodable & FeishuAPIResponse>(
        _ request: URLRequest
    ) async throws -> Response {
        let maxRetries = 3
        for attempt in 0 ... maxRetries {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw IntegrationError.networkError("Non-HTTP response from Feishu API")
            }
            if httpResponse.statusCode == 429, attempt < maxRetries {
                if rateLimitRetryDelaySeconds > 0 {
                    let delay = rateLimitRetryDelaySeconds * pow(2.0, Double(attempt))
                    try await Task.sleep(for: .seconds(delay))
                }
                continue
            }
            guard (200 ..< 300).contains(httpResponse.statusCode) else {
                if let envelope = try? JSONDecoder().decode(FeishuErrorEnvelope.self, from: data),
                   envelope.code != 0 {
                    throw Self.friendlyAPIError(code: envelope.code, message: envelope.msg)
                }
                let body = String(data: data, encoding: .utf8) ?? ""
                throw IntegrationError.httpError(statusCode: httpResponse.statusCode, body: body)
            }
            let decoded: Response
            do {
                decoded = try JSONDecoder().decode(Response.self, from: data)
            } catch {
                throw IntegrationError.decodingError("Feishu API decode failed: \(error.localizedDescription)")
            }
            if decoded.code == 99991400, attempt < maxRetries {
                if rateLimitRetryDelaySeconds > 0 {
                    let delay = rateLimitRetryDelaySeconds * pow(2.0, Double(attempt))
                    try await Task.sleep(for: .seconds(delay))
                }
                continue
            }
            guard decoded.code == 0 else {
                throw Self.friendlyAPIError(code: decoded.code, message: decoded.msg)
            }
            return decoded
        }
        throw IntegrationError.networkError("Feishu API rate limit retries exhausted")
    }

    static func friendlyAPIError(code: Int, message: String) -> IntegrationError {
        switch code {
        case 1061002:
            return .apiError(
                code: code,
                message: "飞书接口参数错误 (1061002)：请检查归档目录配置是否为有效的飞书云盘文件夹链接或知识库节点链接"
            )
        case 131006:
            return .apiError(
                code: code,
                message: "飞书知识库无访问权限 (131006)：请在飞书开放平台开通 wiki:wiki 权限，并将应用机器人添加为该知识空间的成员或管理员（可在知识空间设置中添加含机器人的群，或在节点右上角「… → 更多 → 添加应用」）"
            )
        case 131002:
            return .apiError(
                code: code,
                message: "飞书知识库节点不存在 (131002)：请检查知识库链接是否有效或已被删除"
            )
        case 99991672:
            return .apiError(
                code: code,
                message: "飞书应用缺少接口权限 (99991672)：请重新复制一键导入权限 JSON 到飞书开放平台批量导入并发布应用新版本"
            )
        case 1061004, 91403:
            return .apiError(
                code: code,
                message: "飞书云盘目录无访问权限 (\(code))：请确认应用对该文件夹有编辑权限，或改用「一键创建目录」"
            )
        default:
            return .apiError(code: code, message: message)
        }
    }

    private func formatDate(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private static func categoryDisplayName(_ category: RecordingCategory) -> String {
        switch category {
        case .personalNote: return "个人速记"
        case .oneOnOne: return "1v1 沟通"
        case .meeting: return "多人会议"
        case .lecture: return "讲座学习"
        }
    }

    static func splitText(_ text: String, maxCharacters: Int) -> [String] {
        guard text.count > maxCharacters else { return [text] }
        var chunks: [String] = []
        var currentIndex = text.startIndex
        while currentIndex < text.endIndex {
            let nextIndex = text.index(currentIndex, offsetBy: maxCharacters, limitedBy: text.endIndex) ?? text.endIndex
            chunks.append(String(text[currentIndex ..< nextIndex]))
            currentIndex = nextIndex
        }
        return chunks
    }
}

private protocol FeishuAPIResponse {
    var code: Int { get }
    var msg: String { get }
}

private struct FeishuErrorEnvelope: Decodable {
    let code: Int
    let msg: String
}

private struct WikiNodePayload: Decodable {
    let spaceID: String
    let nodeToken: String
    let objToken: String
    let objType: String?
    let title: String?

    enum CodingKeys: String, CodingKey {
        case spaceID = "space_id"
        case nodeToken = "node_token"
        case objToken = "obj_token"
        case objType = "obj_type"
        case title
    }
}

private struct WikiGetNodeResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        let node: WikiNodePayload?
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct WikiListNodesResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        let items: [WikiNodePayload]?
        let hasMore: Bool?
        let pageToken: String?

        enum CodingKeys: String, CodingKey {
            case items
            case hasMore = "has_more"
            case pageToken = "page_token"
        }
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct CreateWikiNodeRequest: Encodable {
    let objType: String
    let nodeType: String
    let parentNodeToken: String
    let title: String

    enum CodingKeys: String, CodingKey {
        case objType = "obj_type"
        case nodeType = "node_type"
        case parentNodeToken = "parent_node_token"
        case title
    }
}

private struct WikiCreateNodeResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        let node: WikiNodePayload?
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct DriveListFilesResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        struct FileItem: Decodable {
            let token: String
            let name: String
            let type: String
        }
        let files: [FileItem]
        let hasMore: Bool?
        let nextPageToken: String?

        enum CodingKeys: String, CodingKey {
            case files
            case hasMore = "has_more"
            case nextPageToken = "next_page_token"
        }
    }

    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct CreateFolderRequest: Encodable {
    let name: String
    let folderToken: String

    enum CodingKeys: String, CodingKey {
        case name
        case folderToken = "folder_token"
    }
}

private struct CreateFolderResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        let token: String?
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct CreateDocumentRequest: Encodable {
    let folderToken: String
    let title: String

    enum CodingKeys: String, CodingKey {
        case folderToken = "folder_token"
        case title
    }
}

private struct CreateDocumentResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        struct Document: Decodable {
            let documentID: String
            enum CodingKeys: String, CodingKey {
                case documentID = "document_id"
            }
        }
        let document: Document
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct AppendBlocksRequest: Encodable {
    let children: [FeishuDocxBlock]
}

private struct AppendBlocksResponse: Decodable, FeishuAPIResponse {
    struct DataPayload: Decodable {
        struct CreatedTable: Decodable {
            let cells: [String]?
        }
        struct CreatedBlock: Decodable {
            let blockID: String?
            let children: [String]?
            let table: CreatedTable?
            enum CodingKeys: String, CodingKey {
                case blockID = "block_id"
                case children
                case table
            }
        }
        let children: [CreatedBlock]
    }
    let code: Int
    let msg: String
    let data: DataPayload?
}

private struct BatchDeleteChildrenRequest: Encodable {
    let startIndex: Int
    let endIndex: Int

    enum CodingKeys: String, CodingKey {
        case startIndex = "start_index"
        case endIndex = "end_index"
    }
}

private struct BatchDeleteChildrenResponse: Decodable, FeishuAPIResponse {
    let code: Int
    let msg: String
}

// MARK: - Feishu Docx Renderer

public enum FeishuDocxNode: Sendable {
    case leaf(FeishuDocxBlock)
    case container(FeishuDocxBlock, children: [FeishuDocxNode])
    case table(headers: [[FeishuDocxBlock.TextElement]], rows: [[[FeishuDocxBlock.TextElement]]])
}

public struct FeishuDocxRenderer: PushDocumentRenderer {
    private static let maxTextCharactersPerBlock = 1500
    private static let maxTableColumns = 9
    private static let maxTableRows = 30

    public init() {}

    public func render(_ document: PushDocument) -> [FeishuDocxNode] {
        document.nodes.flatMap { renderNode($0) }
    }

    private func renderNode(_ node: PushDocumentNode) -> [FeishuDocxNode] {
        switch node {
        case let .heading(level, spans):
            let elements = makeElements(from: spans)
            guard !elements.isEmpty else { return [] }
            let clamped = min(max(level, 1), 4)
            return [.leaf(.heading(level: clamped, elements: elements))]

        case let .paragraph(spans):
            let elements = makeElements(from: spans)
            guard !elements.isEmpty else { return [] }
            return splitElements(elements, maxCharacters: Self.maxTextCharactersPerBlock).map {
                .leaf(.text(elements: $0))
            }

        case let .bulletItem(spans, children):
            let elements = makeElements(from: spans)
            let chunks = elements.isEmpty ? [[]] : splitElements(elements, maxCharacters: Self.maxTextCharactersPerBlock)
            let renderedChildren = children.flatMap { renderNode($0) }
            var result: [FeishuDocxNode] = []
            for (idx, chunk) in chunks.enumerated() {
                let block: FeishuDocxBlock = chunk.isEmpty ? .bullet("") : .bullet(elements: chunk)
                if idx == 0 && !renderedChildren.isEmpty {
                    result.append(.container(block, children: renderedChildren))
                } else {
                    result.append(.leaf(block))
                }
            }
            return result

        case let .orderedItem(spans, children):
            let elements = makeElements(from: spans)
            let chunks = elements.isEmpty ? [[]] : splitElements(elements, maxCharacters: Self.maxTextCharactersPerBlock)
            let renderedChildren = children.flatMap { renderNode($0) }
            var result: [FeishuDocxNode] = []
            for (idx, chunk) in chunks.enumerated() {
                let block: FeishuDocxBlock = chunk.isEmpty ? .ordered("") : .ordered(elements: chunk)
                if idx == 0 && !renderedChildren.isEmpty {
                    result.append(.container(block, children: renderedChildren))
                } else {
                    result.append(.leaf(block))
                }
            }
            return result

        case let .todoItem(done, spans):
            let elements = makeElements(from: spans)
            let chunks = elements.isEmpty ? [[]] : splitElements(elements, maxCharacters: Self.maxTextCharactersPerBlock)
            return chunks.map { chunk in
                let block: FeishuDocxBlock = chunk.isEmpty ? .todo("", done: done) : .todo(elements: chunk, done: done)
                return .leaf(block)
            }

        case let .quote(children):
            let renderedChildren = children.flatMap { renderNode($0) }
            let safeChildren: [FeishuDocxNode] = renderedChildren.isEmpty ? [.leaf(.text(""))] : renderedChildren
            return [.container(.quoteContainer(), children: safeChildren)]

        case let .callout(tone, emoji, children):
            let colors = calloutColors(for: tone)
            let renderedChildren = children.flatMap { renderNode($0) }
            let safeChildren: [FeishuDocxNode] = renderedChildren.isEmpty ? [.leaf(.text(""))] : renderedChildren
            return [.container(
                .callout(backgroundColor: colors.background, borderColor: colors.border, emojiID: emoji),
                children: safeChildren
            )]

        case let .codeBlock(language, code):
            let langCode = Self.codeLanguageID(for: language)
            let chunks = FeishuDocArchive.splitText(code, maxCharacters: Self.maxTextCharactersPerBlock)
            return chunks.map { chunk in
                .leaf(.code(chunk, language: langCode))
            }

        case .divider:
            return [.leaf(.divider())]

        case let .table(headers, rows):
            let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
            let totalRows = (headers.isEmpty ? 0 : 1) + rows.count
            guard colCount > 0, totalRows > 0 else { return [] }

            if colCount > Self.maxTableColumns || totalRows > Self.maxTableRows {
                // Fallback to readable bullet rows when exceeding safe Feishu table dimensions
                var fallbackNodes: [FeishuDocxNode] = []
                for row in rows {
                    var rowElements: [FeishuDocxBlock.TextElement] = []
                    for (idx, cell) in row.enumerated() {
                        if idx > 0 {
                            rowElements.append(.init(textRun: .init(content: "  |  ", textElementStyle: .init(textColor: 7))))
                        }
                        if idx < headers.count {
                            let headerElements = makeElements(from: headers[idx]).map { $0.withBold() }
                            if !headerElements.isEmpty {
                                rowElements.append(contentsOf: headerElements)
                                rowElements.append(.init(textRun: .init(content: "：", textElementStyle: .init(bold: true))))
                            }
                        }
                        rowElements.append(contentsOf: makeElements(from: cell))
                    }
                    if !rowElements.isEmpty {
                        fallbackNodes.append(.leaf(.bullet(elements: rowElements)))
                    }
                }
                return fallbackNodes
            }

            let headerElements = headers.map { makeElements(from: $0) }
            let rowElements = rows.map { row in row.map { makeElements(from: $0) } }
            return [.table(headers: headerElements, rows: rowElements)]
        }
    }

    func makeElements(from spans: [PushInlineSpan]) -> [FeishuDocxBlock.TextElement] {
        spans.compactMap { span in
            guard !span.text.isEmpty else { return nil }
            let encodedLink: FeishuDocxBlock.TextElement.LinkPayload?
            if let rawURL = span.linkURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURL.isEmpty {
                let encoded = Self.percentEncodeFeishuLinkURL(rawURL)
                encodedLink = .init(url: encoded)
            } else {
                encodedLink = nil
            }
            let textColor = Self.textColor(for: span.emphasis)
            let style = FeishuDocxBlock.TextElement.TextElementStyle(
                bold: span.bold ? true : nil,
                italic: span.italic ? true : nil,
                strikethrough: span.strikethrough ? true : nil,
                inlineCode: span.inlineCode ? true : nil,
                textColor: textColor,
                backgroundColor: nil,
                link: encodedLink
            )
            let effectiveStyle = style.isEmpty ? nil : style
            return FeishuDocxBlock.TextElement(
                textRun: .init(content: span.text, textElementStyle: effectiveStyle)
            )
        }
    }

    func splitElements(
        _ elements: [FeishuDocxBlock.TextElement],
        maxCharacters: Int
    ) -> [[FeishuDocxBlock.TextElement]] {
        guard !elements.isEmpty else { return [] }
        let limit = max(1, maxCharacters)
        var chunks: [[FeishuDocxBlock.TextElement]] = []
        var current: [FeishuDocxBlock.TextElement] = []
        var currentCount = 0

        for element in elements {
            let content = element.textRun.content
            let style = element.textRun.textElementStyle
            var remainingStart = content.startIndex

            while remainingStart < content.endIndex {
                let spaceLeft = limit - currentCount
                if spaceLeft <= 0 {
                    chunks.append(current)
                    current = []
                    currentCount = 0
                    continue
                }
                let takeEnd = content.index(remainingStart, offsetBy: spaceLeft, limitedBy: content.endIndex) ?? content.endIndex
                let slice = String(content[remainingStart ..< takeEnd])
                current.append(.init(textRun: .init(content: slice, textElementStyle: style)))
                currentCount += slice.count
                remainingStart = takeEnd
                if currentCount >= limit && remainingStart < content.endIndex {
                    chunks.append(current)
                    current = []
                    currentCount = 0
                }
            }
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private func calloutColors(for tone: PushCalloutTone) -> (background: Int, border: Int) {
        switch tone {
        case .info:
            return (background: 5, border: 5)
        case .summary:
            return (background: 2, border: 2)
        case .note:
            return (background: 15, border: 7)
        }
    }

    private static func textColor(for emphasis: PushTextEmphasis) -> Int? {
        switch emphasis {
        case .normal: return nil
        case .muted: return 7
        case .accent: return 5
        case .warning: return 2
        }
    }

    private static func percentEncodeFeishuLinkURL(_ rawURL: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return rawURL.addingPercentEncoding(withAllowedCharacters: allowed) ?? rawURL
    }

    private static func codeLanguageID(for language: String?) -> Int {
        guard let normalized = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !normalized.isEmpty else {
            return 1
        }
        switch normalized {
        case "bash", "sh", "shell", "zsh": return 7
        case "css": return 12
        case "go", "golang": return 22
        case "html": return 24
        case "json": return 28
        case "java": return 29
        case "javascript", "js": return 30
        case "markdown", "md": return 39
        case "python", "py": return 49
        case "sql": return 56
        case "swift": return 60
        case "typescript", "ts": return 63
        case "yaml", "yml": return 67
        default: return 1
        }
    }
}

public struct FeishuDocxBlock: Encodable, Sendable {
    public struct EmptyPayload: Encodable, Sendable {
        public init() {}
    }

    public struct TextElement: Encodable, Sendable {
        public struct LinkPayload: Encodable, Sendable {
            public let url: String
            public init(url: String) {
                self.url = url
            }
        }

        public struct TextElementStyle: Encodable, Sendable {
            public let bold: Bool?
            public let italic: Bool?
            public let strikethrough: Bool?
            public let inlineCode: Bool?
            public let textColor: Int?
            public let backgroundColor: Int?
            public let link: LinkPayload?

            public init(
                bold: Bool? = nil,
                italic: Bool? = nil,
                strikethrough: Bool? = nil,
                inlineCode: Bool? = nil,
                textColor: Int? = nil,
                backgroundColor: Int? = nil,
                link: LinkPayload? = nil
            ) {
                self.bold = bold
                self.italic = italic
                self.strikethrough = strikethrough
                self.inlineCode = inlineCode
                self.textColor = textColor
                self.backgroundColor = backgroundColor
                self.link = link
            }

            var isEmpty: Bool {
                bold == nil && italic == nil && strikethrough == nil
                    && inlineCode == nil && textColor == nil && backgroundColor == nil && link == nil
            }

            enum CodingKeys: String, CodingKey {
                case bold
                case italic
                case strikethrough
                case inlineCode = "inline_code"
                case textColor = "text_color"
                case backgroundColor = "background_color"
                case link
            }
        }

        public struct TextRun: Encodable, Sendable {
            public let content: String
            public let textElementStyle: TextElementStyle?

            public init(content: String, textElementStyle: TextElementStyle? = nil) {
                self.content = content
                self.textElementStyle = textElementStyle
            }

            enum CodingKeys: String, CodingKey {
                case content
                case textElementStyle = "text_element_style"
            }
        }

        public let textRun: TextRun

        public init(textRun: TextRun) {
            self.textRun = textRun
        }

        func withBold() -> TextElement {
            let existing = textRun.textElementStyle
            let updated = TextElementStyle(
                bold: true,
                italic: existing?.italic,
                strikethrough: existing?.strikethrough,
                inlineCode: existing?.inlineCode,
                textColor: existing?.textColor,
                backgroundColor: existing?.backgroundColor,
                link: existing?.link
            )
            return TextElement(textRun: TextRun(content: textRun.content, textElementStyle: updated))
        }

        enum CodingKeys: String, CodingKey {
            case textRun = "text_run"
        }
    }

    public struct TextPayload: Encodable, Sendable {
        public let elements: [TextElement]
    }

    public struct CodeStyle: Encodable, Sendable {
        public let language: Int
        public let wrap: Bool
    }

    public struct CodePayload: Encodable, Sendable {
        public let style: CodeStyle
        public let elements: [TextElement]
    }

    public struct TodoStyle: Encodable, Sendable {
        public let done: Bool
    }

    public struct TodoPayload: Encodable, Sendable {
        public let style: TodoStyle
        public let elements: [TextElement]
    }

    public struct CalloutPayload: Encodable, Sendable {
        public let backgroundColor: Int
        public let borderColor: Int
        public let emojiID: String

        enum CodingKeys: String, CodingKey {
            case backgroundColor = "background_color"
            case borderColor = "border_color"
            case emojiID = "emoji_id"
        }
    }

    public struct TableProperty: Encodable, Sendable {
        public let rowSize: Int
        public let columnSize: Int
        public let headerRow: Bool

        enum CodingKeys: String, CodingKey {
            case rowSize = "row_size"
            case columnSize = "column_size"
            case headerRow = "header_row"
        }
    }

    public struct TablePayload: Encodable, Sendable {
        public let property: TableProperty
    }

    public let blockType: Int
    public let text: TextPayload?
    public let heading1: TextPayload?
    public let heading2: TextPayload?
    public let heading3: TextPayload?
    public let heading4: TextPayload?
    public let bullet: TextPayload?
    public let ordered: TextPayload?
    public let code: CodePayload?
    public let todo: TodoPayload?
    public let callout: CalloutPayload?
    public let divider: EmptyPayload?
    public let table: TablePayload?
    public let quoteContainer: EmptyPayload?

    enum CodingKeys: String, CodingKey {
        case blockType = "block_type"
        case text
        case heading1
        case heading2
        case heading3
        case heading4
        case bullet
        case ordered
        case code
        case todo
        case callout
        case divider
        case table
        case quoteContainer = "quote_container"
    }

    private static func make(
        blockType: Int,
        text: TextPayload? = nil,
        heading1: TextPayload? = nil,
        heading2: TextPayload? = nil,
        heading3: TextPayload? = nil,
        heading4: TextPayload? = nil,
        bullet: TextPayload? = nil,
        ordered: TextPayload? = nil,
        code: CodePayload? = nil,
        todo: TodoPayload? = nil,
        callout: CalloutPayload? = nil,
        divider: EmptyPayload? = nil,
        table: TablePayload? = nil,
        quoteContainer: EmptyPayload? = nil
    ) -> FeishuDocxBlock {
        FeishuDocxBlock(
            blockType: blockType,
            text: text,
            heading1: heading1,
            heading2: heading2,
            heading3: heading3,
            heading4: heading4,
            bullet: bullet,
            ordered: ordered,
            code: code,
            todo: todo,
            callout: callout,
            divider: divider,
            table: table,
            quoteContainer: quoteContainer
        )
    }

    static func text(_ content: String) -> FeishuDocxBlock {
        text(elements: [TextElement(textRun: .init(content: content))])
    }

    static func text(elements: [TextElement]) -> FeishuDocxBlock {
        make(blockType: 2, text: TextPayload(elements: elements))
    }

    static func heading(level: Int, elements: [TextElement]) -> FeishuDocxBlock {
        switch level {
        case 1: return make(blockType: 3, heading1: TextPayload(elements: elements))
        case 2: return make(blockType: 4, heading2: TextPayload(elements: elements))
        case 3: return make(blockType: 5, heading3: TextPayload(elements: elements))
        default: return make(blockType: 6, heading4: TextPayload(elements: elements))
        }
    }

    static func heading2(_ content: String) -> FeishuDocxBlock {
        heading(level: 2, elements: [TextElement(textRun: .init(content: content))])
    }

    static func bullet(_ content: String) -> FeishuDocxBlock {
        bullet(elements: [TextElement(textRun: .init(content: content))])
    }

    static func bullet(elements: [TextElement]) -> FeishuDocxBlock {
        make(blockType: 12, bullet: TextPayload(elements: elements))
    }

    static func ordered(_ content: String) -> FeishuDocxBlock {
        ordered(elements: [TextElement(textRun: .init(content: content))])
    }

    static func ordered(elements: [TextElement]) -> FeishuDocxBlock {
        make(blockType: 13, ordered: TextPayload(elements: elements))
    }

    static func code(_ content: String, language: Int = 1, wrap: Bool = true) -> FeishuDocxBlock {
        make(
            blockType: 14,
            code: CodePayload(
                style: CodeStyle(language: language, wrap: wrap),
                elements: [TextElement(textRun: .init(content: content))]
            )
        )
    }

    static func todo(_ content: String, done: Bool) -> FeishuDocxBlock {
        todo(elements: [TextElement(textRun: .init(content: content))], done: done)
    }

    static func todo(elements: [TextElement], done: Bool) -> FeishuDocxBlock {
        make(blockType: 17, todo: TodoPayload(style: TodoStyle(done: done), elements: elements))
    }

    static func callout(backgroundColor: Int, borderColor: Int, emojiID: String) -> FeishuDocxBlock {
        make(
            blockType: 19,
            callout: CalloutPayload(backgroundColor: backgroundColor, borderColor: borderColor, emojiID: emojiID)
        )
    }

    static func divider() -> FeishuDocxBlock {
        make(blockType: 22, divider: EmptyPayload())
    }

    static func table(rowSize: Int, columnSize: Int, headerRow: Bool) -> FeishuDocxBlock {
        make(
            blockType: 31,
            table: TablePayload(property: TableProperty(rowSize: rowSize, columnSize: columnSize, headerRow: headerRow))
        )
    }

    static func quoteContainer() -> FeishuDocxBlock {
        make(blockType: 34, quoteContainer: EmptyPayload())
    }
}
