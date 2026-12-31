import Foundation
import os
import Testing
@testable import ClerkCore

@Suite("Integrations: Feishu")
struct FeishuIntegrationsTests {
    @Test func authClientCachesTokenAndRefreshesFiveMinutesBeforeExpiry() async throws {
        let fetchCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let currentNow = OSAllocatedUnfairLock<Date>(initialState: Date(timeIntervalSince1970: 1_000_000))

        let session = MockURLProtocol.makeSession { request in
            let count = fetchCount.withLock { c -> Int in
                c += 1
                return c
            }
            #expect(request.url?.path == "/open-apis/auth/v3/tenant_access_token/internal")
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "code": 0,
                    "msg": "ok",
                    "tenant_access_token": "t-token-\(count)",
                    "expire": 7200,
                ]
            )
        }

        let authClient = FeishuAuthClient(
            appID: "cli_123",
            appSecret: "sec_456",
            session: session,
            nowProvider: { currentNow.withLock { $0 } }
        )

        // First fetch
        let token1 = try await authClient.tenantAccessToken()
        #expect(token1 == "t-token-1")
        #expect(fetchCount.withLock { $0 } == 1)

        // Advance 1 hour (still > 5 min before expiry): should use cache
        currentNow.withLock { $0 = Date(timeIntervalSince1970: 1_003_600) }
        let token2 = try await authClient.tenantAccessToken()
        #expect(token2 == "t-token-1")
        #expect(fetchCount.withLock { $0 } == 1)

        // Advance to 4 minutes before expiry (within 5 min refresh window): should refresh
        currentNow.withLock { $0 = Date(timeIntervalSince1970: 1_000_000 + 7200 - 240) }
        let token3 = try await authClient.tenantAccessToken()
        #expect(token3 == "t-token-2")
        #expect(fetchCount.withLock { $0 } == 2)
    }

    @Test func docArchiveCreatesMonthlyFolderBatchesBlocksAndUsesCacheCallbacks() async throws {
        let stateLock = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
        let blockBatchCounts = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let sawCallout = OSAllocatedUnfairLock<Bool>(initialState: false)
        let sawTodo = OSAllocatedUnfairLock<Bool>(initialState: false)
        let folderCreateCount = OSAllocatedUnfairLock<Int>(initialState: 0)

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""

            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-doc", "expire": 7200]
                )
            }

            if path == "/open-apis/drive/v1/files", method == "GET" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": ["files": [], "has_more": false],
                    ]
                )
            }

            if path == "/open-apis/drive/v1/files/create_folder", method == "POST" {
                folderCreateCount.withLock { $0 += 1 }
                let body = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
                #expect(json["name"] as? String == "2026-12")
                #expect(json["folder_token"] as? String == "fld_root")
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_2026_12"]]
                )
            }

            if path == "/open-apis/docx/v1/documents", method == "POST" {
                let body = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
                #expect(json["folder_token"] as? String == "fld_2026_12")
                #expect(json["title"] as? String == "飞书同步测试(2026-12-16)")
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": ["document": ["document_id": "dox_999", "title": json["title"] ?? ""]],
                    ]
                )
            }

            if path.contains("/open-apis/docx/v1/documents/dox_999/blocks/"), method == "POST" {
                let body = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
                let children = json["children"] as? [[String: Any]] ?? []
                let childrenCount = children.count
                blockBatchCounts.withLock { $0.append(childrenCount) }

                for block in children {
                    let blockType = block["block_type"] as? Int
                    if blockType == 19 { sawCallout.withLock { $0 = true } }
                    if blockType == 17 { sawTodo.withLock { $0 = true } }
                }

                let created = children.enumerated().map { idx, _ in ["block_id": "blk_\(idx)"] }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["children": created]]
                )
            }

            throw IntegrationError.invalidURL("Unhandled mock path: \(method) \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let utc = TimeZone(secondsFromGMT: 0)!
        let docArchive = FeishuDocArchive(
            authClient: authClient,
            rootFolderToken: "fld_root",
            session: session,
            timeZone: utc,
            maxBlocksPerBatch: 50,
            cacheLookup: { key in stateLock.withLock { $0[key] } },
            cacheStore: { key, value in stateLock.withLock { $0[key] = value } }
        )

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 16
        comps.hour = 10
        comps.minute = 0
        comps.timeZone = utc
        let recordedAt = Calendar(identifier: .gregorian).date(from: comps)!

        // Summary discussion markdown should be batched and full raw transcript excluded
        let discussionLines = (0 ..< 60).map { i in "- 议题要点 \(i)：总结内容" }.joined(separator: "\n")

        let artifact = MeetingArtifact(
            recordingID: "rec-feishu-1",
            title: "飞书同步测试",
            category: .meeting,
            recordedAt: recordedAt,
            duration: 60,
            summary: "测试摘要",
            actionItems: [ActionItem(description: "跟进上线", owner: "王五", due: "周五")],
            decisions: ["通过方案"],
            keyTopics: ["飞书"],
            summaryDiscussionMarkdown: "### 1. 讨论总结 `[00:00 - 01:00]`\n\(discussionLines)",
            cleanedTranscript: [SpeakerSegment(start: 0, end: 5, speaker: "A", text: "不应上传的逐字稿内容")],
            rawTranscript: [SpeakerSegment(start: 0, end: 5, speaker: "A", text: "不应上传的原始逐字稿")]
        )

        let record = try await docArchive.archive(artifact: artifact)
        #expect(record.targetID == "feishu_doc")
        #expect(record.externalID == "dox_999")
        #expect(record.location == "https://feishu.cn/docx/dox_999")
        #expect(sawCallout.withLock { $0 })
        #expect(sawTodo.withLock { $0 })
        #expect(folderCreateCount.withLock { $0 } == 1)

        // All batch sizes must be <= 50, and body must have been split across > 1 batch
        let batches = blockBatchCounts.withLock { $0 }
        #expect(batches.allSatisfy { $0 <= 50 })
        #expect(batches.count >= 4)

        // Second run in same month should hit cache and NOT create folder again
        _ = try await docArchive.archive(artifact: artifact)
        #expect(folderCreateCount.withLock { $0 } == 1)
    }

    @Test func docArchiveRendersRichBlocksTablesNestedListsAndRetriesRateLimits() async throws {
        let blockRequests = OSAllocatedUnfairLock<[(path: String, body: String)]>(initialState: [])
        let rateLimitHitOnce = OSAllocatedUnfairLock<Bool>(initialState: false)
        let sawBlockTypes = OSAllocatedUnfairLock<Set<Int>>(initialState: [])
        let populatedTableCells = OSAllocatedUnfairLock<[String]>(initialState: [])

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""

            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-rich", "expire": 7200]
                )
            }
            if path == "/open-apis/drive/v1/files", method == "GET" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["files": [], "has_more": false]]
                )
            }
            if path == "/open-apis/drive/v1/files/create_folder", method == "POST" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_rich_month"]]
                )
            }
            if path == "/open-apis/docx/v1/documents", method == "POST" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["document": ["document_id": "dox_rich"]]]
                )
            }
            if path.contains("/open-apis/docx/v1/documents/dox_rich/blocks/"), method == "POST" {
                let firstTime = rateLimitHitOnce.withLock { hit -> Bool in
                    if !hit {
                        hit = true
                        return true
                    }
                    return false
                }
                if firstTime {
                    return try MockURLProtocol.jsonResponse(
                        url: request.url!,
                        statusCode: 429,
                        jsonObject: ["code": 99991400, "msg": "rate limited"]
                    )
                }

                let bodyData = MockURLProtocol.requestBodyData(from: request)!
                let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
                blockRequests.withLock { $0.append((path: path, body: bodyString)) }

                if path.contains("/blocks/cell_") {
                    populatedTableCells.withLock { $0.append(path) }
                }

                let json = try JSONSerialization.jsonObject(with: bodyData) as! [String: Any]
                let children = json["children"] as? [[String: Any]] ?? []
                var created: [[String: Any]] = []
                for (idx, block) in children.enumerated() {
                    if let bt = block["block_type"] as? Int {
                        _ = sawBlockTypes.withLock { $0.insert(bt) }
                        if bt == 31 {
                            created.append([
                                "block_id": "tbl_\(idx)",
                                "table": ["cells": ["cell_0", "cell_1", "cell_2", "cell_3"]],
                            ])
                            continue
                        }
                    }
                    created.append(["block_id": "blk_\(idx)"])
                }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["children": created]]
                )
            }

            throw IntegrationError.invalidURL("Unhandled mock path: \(method) \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let docArchive = FeishuDocArchive(
            authClient: authClient,
            rootFolderToken: "fld_root",
            session: session,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            maxBlocksPerBatch: 50,
            rateLimitRetryDelaySeconds: 0
        )

        let richDiscussion = """
        ### 1. 方案讨论 `[00:00 - 05:00]`
        - 架构方案：采用 **模块化设计** 与 [参考文档](https://example.com/spec)
          - 子项：支持可配置布局
        1. 第一步梳理模型
        > 重要原则：协同只有一份事实
        ```json
        {"ok": true}
        ```
        ---
        | 模块 | 负责人 |
        | --- | --- |
        | 前端 | 橘子 |
        """

        let artifact = MeetingArtifact(
            recordingID: "rec-rich-1",
            title: "富文本推送测试",
            category: .meeting,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 300,
            summary: "1）完成架构对齐。2）确认排期。",
            actionItems: [ActionItem(description: "完善方案", owner: "橘子", due: "下周一")],
            decisions: ["排期策略：先一期后二期"],
            keyTopics: ["架构", "排期"],
            speakerProfiles: [
                SpeakerProfile(id: "S0", inferredName: "主讲人", roleDescription: "主持讲解"),
                SpeakerProfile(id: "S1", inferredName: "主讲人", roleDescription: "同一主讲人，声纹误拆"),
            ],
            summaryDiscussionMarkdown: richDiscussion,
            correctionNotes: "不应出现在飞书总结中的纠错记录",
            cleanedTranscript: [SpeakerSegment(start: 0, end: 5, speaker: "S0", text: "不应上传的逐字稿")],
            rawTranscript: []
        )

        let record = try await docArchive.archive(artifact: artifact)
        #expect(record.externalID == "dox_rich")
        #expect(rateLimitHitOnce.withLock { $0 })

        let types = sawBlockTypes.withLock { $0 }
        // Callout(19), H2(4), H3(5), Bullet(12), Ordered(13), Code(14), Todo(17), Divider(22), Table(31), Quote(34)
        for expected in [2, 4, 5, 12, 13, 14, 17, 19, 22, 31, 34] {
            #expect(types.contains(expected), "Expected Feishu block_type \(expected)")
        }

        let cellPaths = populatedTableCells.withLock { $0 }
        #expect(cellPaths.count == 4)

        let allBodies = blockRequests.withLock { $0.map(\.body).joined(separator: "\n") }
        #expect(!allBodies.contains("不应出现在飞书总结中的纠错记录"))
        #expect(!allBodies.contains("不应上传的逐字稿"))
        #expect(!allBodies.contains("**模块化设计**"))
        #expect(allBodies.contains("https%3A%2F%2Fexample.com%2Fspec"))
        #expect(allBodies.contains("\"bold\":true"))
        #expect(allBodies.contains("\"inline_code\":true"))
    }

    @Test func botCardNotifierBuildsCardWithMaxFiveActionItemsAndSendsTest() async throws {
        struct CapturedIMRequest: Sendable {
            let url: String
            let bodyData: Data
        }
        let sentRequests = OSAllocatedUnfairLock<[CapturedIMRequest]>(initialState: [])

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-bot", "expire": 7200]
                )
            }
            if path == "/open-apis/im/v1/messages" {
                let data = MockURLProtocol.requestBodyData(from: request)!
                sentRequests.withLock { $0.append(CapturedIMRequest(url: request.url!.absoluteString, bodyData: data)) }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["message_id": "om_123"]]
                )
            }
            throw IntegrationError.invalidURL("Unhandled path: \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let notifier = FeishuBotCardNotifier(
            authClient: authClient,
            receiveID: "oc_chat_123",
            receiveIDType: .chatID,
            session: session
        )

        let items = (1 ... 7).map { i in
            ActionItem(description: "待办\(i)", owner: "负责人\(i)", due: nil)
        }
        let artifact = MeetingArtifact(
            recordingID: "rec-bot-1",
            title: "周会纪要",
            category: .meeting,
            recordedAt: Date(),
            duration: 185,
            summary: "本周完成核心模块开发。",
            actionItems: items,
            decisions: [],
            keyTopics: [],
            cleanedTranscript: [],
            rawTranscript: []
        )
        let archives = [
            ArchiveRecord(
                targetID: "feishu_doc",
                title: "2026-12-16 10:00 周会纪要",
                location: "https://feishu.cn/docx/dox_abc",
                externalID: "dox_abc"
            ),
        ]

        try await notifier.notify(artifact: artifact, archives: archives)
        try await notifier.sendTest()

        let requests = sentRequests.withLock { $0 }
        #expect(requests.count == 2)

        let first = requests[0]
        let firstBody = try JSONSerialization.jsonObject(with: first.bodyData) as! [String: Any]
        #expect(first.url.contains("receive_id_type=chat_id"))
        #expect(firstBody["receive_id"] as? String == "oc_chat_123")
        #expect(firstBody["msg_type"] as? String == "text")

        let firstContentString = try #require(firstBody["content"] as? String)
        let firstContent = try JSONSerialization.jsonObject(with: Data(firstContentString.utf8)) as! [String: Any]
        #expect(firstContent["text"] as? String == "周会纪要（3分5秒）\nhttps://feishu.cn/docx/dox_abc")

        let second = requests[1]
        let secondBody = try JSONSerialization.jsonObject(with: second.bodyData) as! [String: Any]
        #expect(secondBody["msg_type"] as? String == "text")
        let secondContentString = try #require(secondBody["content"] as? String)
        let secondContent = try JSONSerialization.jsonObject(with: Data(secondContentString.utf8)) as! [String: Any]
        #expect(secondContent["text"] as? String == "Clerk 飞书推送测试成功，后续新录音将自动推送飞书云文档链接。")
    }

    @Test func botNotifierThrowsWhenFeishuDocURLMissing() async throws {
        let messageCallCount = OSAllocatedUnfairLock(initialState: 0)
        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-bot-missing", "expire": 7200]
                )
            }
            if path == "/open-apis/im/v1/messages" {
                messageCallCount.withLock { $0 += 1 }
                throw IntegrationError.invalidURL("Should not call messages API without feishu_doc URL")
            }
            throw IntegrationError.invalidURL("Unhandled path: \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let notifier = FeishuBotCardNotifier(
            authClient: authClient,
            receiveID: "oc_chat_123",
            receiveIDType: .chatID,
            session: session
        )
        let artifact = MeetingArtifact(
            recordingID: "rec-bot-nodoc",
            title: "无云文档会议",
            category: .meeting,
            recordedAt: Date(),
            duration: 60,
            summary: "摘要",
            actionItems: [],
            decisions: [],
            keyTopics: [],
            cleanedTranscript: [],
            rawTranscript: []
        )

        do {
            try await notifier.notify(artifact: artifact, archives: [])
            Issue.record("Expected missing feishu_doc URL to throw invalidConfiguration")
        } catch let error as IntegrationError {
            if case .invalidConfiguration(let message) = error {
                #expect(message.contains("未生成飞书云文档"))
            } else {
                Issue.record("Unexpected IntegrationError: \(error)")
            }
        }
        #expect(messageCallCount.withLock { $0 } == 0)
    }

    @Test func setupHelperExtractsFolderTokensAndResolvesUsersChatsAndFolder() async throws {
        #expect(FeishuSetupHelper.extractFolderToken(from: " fldcnABC123 ") == "fldcnABC123")
        #expect(
            FeishuSetupHelper.extractFolderToken(from: "https://example.feishu.cn/drive/folder/fldcnXYZ789?from=from_copylink")
                == "fldcnXYZ789"
        )
        #expect(
            FeishuSetupHelper.extractFolderToken(from: "https://company.larksuite.com/drive/folder/fldcnLARK111/")
                == "fldcnLARK111"
        )
        #expect(FeishuSetupHelper.normalizeMobile("138-0013-8000") == "+8613800138000")

        let capturedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])
        let permissionBody = OSAllocatedUnfairLock<Data?>(initialState: nil)

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            capturedPaths.withLock { $0.append("\(method) \(path)") }

            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-setup", "expire": 7200]
                )
            }
            if path == "/open-apis/contact/v3/users/batch_get_id" {
                let data = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                if let mobiles = json["mobiles"] as? [String] {
                    #expect(mobiles == ["+8613800138000"])
                    return try MockURLProtocol.jsonResponse(
                        url: request.url!,
                        jsonObject: ["code": 0, "msg": "ok", "data": ["user_list": [["user_id": "ou_mobile_1"]]]]
                    )
                }
                if let emails = json["emails"] as? [String] {
                    #expect(emails == ["alice@example.com"])
                    return try MockURLProtocol.jsonResponse(
                        url: request.url!,
                        jsonObject: ["code": 0, "msg": "ok", "data": ["user_list": [["open_id": "ou_email_2"]]]]
                    )
                }
            }
            if path == "/open-apis/im/v1/chats" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": [
                            "items": [
                                ["chat_id": "oc_111", "name": "产品周会群"],
                                ["chat_id": "oc_222", "name": ""],
                            ],
                        ],
                    ]
                )
            }
            if path == "/open-apis/drive/explorer/v2/root_folder/meta" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_app_root"]]
                )
            }
            if path == "/open-apis/drive/v1/files" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["files": []]]
                )
            }
            if path == "/open-apis/drive/v1/files/create_folder" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_clerk_archive"]]
                )
            }
            if path == "/open-apis/drive/v1/permissions/fld_clerk_archive/members" {
                let data = MockURLProtocol.requestBodyData(from: request)!
                permissionBody.withLock { $0 = data }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok"]
                )
            }
            throw IntegrationError.invalidURL("Unhandled path: \(method) \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let helper = FeishuSetupHelper(authClient: authClient, session: session)

        let byMobile = try await helper.lookupUserOpenID(identifier: "13800138000")
        #expect(byMobile.openID == "ou_mobile_1")

        let byEmail = try await helper.lookupUserOpenID(identifier: "alice@example.com")
        #expect(byEmail.openID == "ou_email_2")

        let chats = try await helper.listBotChats()
        #expect(chats == [
            FeishuChatSummary(id: "oc_111", name: "产品周会群"),
            FeishuChatSummary(id: "oc_222", name: "oc_222"),
        ])

        let folderResult = try await helper.setupArchiveFolder(
            folderName: FeishuSetupHelper.defaultArchiveFolderName,
            shareWithReceiveID: "ou_mobile_1",
            receiveIDType: .openID
        )
        #expect(folderResult.folderToken == "fld_clerk_archive")
        #expect(folderResult.folderName == "Clerk 归档")
        #expect(folderResult.folderURL == "https://feishu.cn/drive/folder/fld_clerk_archive")
        #expect(folderResult.createdNew == true)
        #expect(folderResult.sharedWithTarget == true)

        let permData = try #require(permissionBody.withLock { $0 })
        let perm = try JSONSerialization.jsonObject(with: permData) as! [String: Any]
        #expect(perm["member_type"] as? String == "openid")
        #expect(perm["member_id"] as? String == "ou_mobile_1")
        #expect(perm["perm"] as? String == "full_access")
    }

    @Test func setupArchiveFolderReusesLegacyFolderWithoutCreatingDuplicate() async throws {
        let createCalled = OSAllocatedUnfairLock(initialState: false)
        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-legacy", "expire": 7200]
                )
            }
            if path == "/open-apis/drive/explorer/v2/root_folder/meta" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_app_root"]]
                )
            }
            if path == "/open-apis/drive/v1/files" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": [
                            "files": [
                                ["token": "fld_legacy_archive", "name": "书记员归档", "type": "folder"],
                            ],
                        ],
                    ]
                )
            }
            if path == "/open-apis/drive/v1/files/create_folder" {
                createCalled.withLock { $0 = true }
                throw IntegrationError.invalidURL("Should not create a new folder when legacy folder exists")
            }
            throw IntegrationError.invalidURL("Unhandled path: \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let helper = FeishuSetupHelper(authClient: authClient, session: session)

        let result = try await helper.setupArchiveFolder()
        #expect(result.folderToken == "fld_legacy_archive")
        #expect(result.folderName == "书记员归档")
        #expect(result.folderURL == "https://feishu.cn/drive/folder/fld_legacy_archive")
        #expect(result.createdNew == false)
        #expect(createCalled.withLock { $0 } == false)
    }

    @Test func parseArchiveTargetHandlesDriveWikiTokensAndInvalidLinks() {
        #expect(FeishuSetupHelper.requiredPermissionsJSON.contains("\"wiki:wiki\""))
        #expect(FeishuSetupHelper.parseArchiveTarget(from: "   ") == .empty)
        #expect(FeishuSetupHelper.normalizeArchiveTargetInput("   ") == "")

        #expect(
            FeishuSetupHelper.parseArchiveTarget(from: "fldcnABC123")
                == .valid(.driveFolder(token: "fldcnABC123", webBaseURL: nil))
        )
        #expect(
            FeishuSetupHelper.parseArchiveTarget(from: "https://example.feishu.cn/drive/folder/fldcnXYZ789?from=copy")
                == .valid(.driveFolder(token: "fldcnXYZ789", webBaseURL: URL(string: "https://example.feishu.cn")!))
        )
        #expect(
            FeishuSetupHelper.normalizeArchiveTargetInput("https://example.feishu.cn/drive/folder/fldcnXYZ789?from=copy")
                == "fldcnXYZ789"
        )

        let wikiURL = "https://example.feishu.cn/wiki/wikcnRootNodeToken001?from=from_copylink#section"
        #expect(
            FeishuSetupHelper.parseArchiveTarget(from: wikiURL)
                == .valid(.wikiNode(nodeToken: "wikcnRootNodeToken001", webBaseURL: URL(string: "https://example.feishu.cn")!))
        )
        #expect(
            FeishuSetupHelper.normalizeArchiveTargetInput(wikiURL)
                == "https://example.feishu.cn/wiki/wikcnRootNodeToken001"
        )

        if case .invalid = FeishuSetupHelper.parseArchiveTarget(from: "https://example.feishu.cn/docx/doxcn123") {
            // expected
        } else {
            Issue.record("Expected /docx/ URL to be rejected")
        }
        if case .invalid = FeishuSetupHelper.parseArchiveTarget(from: "https://example.feishu.cn/wiki/space/12345") {
            // expected
        } else {
            Issue.record("Expected /wiki/space/ URL to be rejected")
        }
        if case .invalid = FeishuSetupHelper.parseArchiveTarget(from: "https://example.feishu.cn/wiki/settings/12345") {
            // expected
        } else {
            Issue.record("Expected /wiki/settings/ URL to be rejected")
        }
    }

    @Test func docArchiveSupportsWikiNodeWithMonthlySubnodeAndCaching() async throws {
        let stateLock = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
        let monthNodeCreateCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let docBlockWrites = OSAllocatedUnfairLock<Int>(initialState: 0)

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""

            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-wiki", "expire": 7200]
                )
            }
            if path == "/open-apis/wiki/v2/spaces/get_node", method == "GET" {
                #expect(request.url?.query?.contains("token=wikcnRootNodeToken001") == true)
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": [
                            "node": [
                                "space_id": "space_999",
                                "node_token": "wikcnRootNodeToken001",
                                "obj_token": "dox_root_wiki",
                                "obj_type": "docx",
                                "title": "会议纪要根目录",
                            ],
                        ],
                    ]
                )
            }
            if path == "/open-apis/wiki/v2/spaces/space_999/nodes", method == "GET" {
                #expect(request.url?.query?.contains("parent_node_token=wikcnRootNodeToken001") == true)
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": [
                            "items": [],
                            "has_more": false,
                        ],
                    ]
                )
            }
            if path == "/open-apis/wiki/v2/spaces/space_999/nodes", method == "POST" {
                let data = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]

                let title = json["title"] as? String ?? ""
                if title == "2026-12" {
                    monthNodeCreateCount.withLock { $0 += 1 }
                    #expect(json["parent_node_token"] as? String == "wikcnRootNodeToken001")
                    return try MockURLProtocol.jsonResponse(
                        url: request.url!,
                        jsonObject: [
                            "code": 0,
                            "msg": "ok",
                            "data": [
                                "node": [
                                    "space_id": "space_999",
                                    "node_token": "node_month_2026_12",
                                    "obj_token": "dox_month_2026_12",
                                    "obj_type": "docx",
                                    "title": "2026-12",
                                ],
                            ],
                        ]
                    )
                }

                #expect(json["parent_node_token"] as? String == "node_month_2026_12")
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: [
                        "code": 0,
                        "msg": "ok",
                        "data": [
                            "node": [
                                "space_id": "space_999",
                                "node_token": "node_meeting_001",
                                "obj_token": "dox_meeting_001",
                                "obj_type": "docx",
                                "title": title,
                            ],
                        ],
                    ]
                )
            }
            if path.contains("/open-apis/docx/v1/documents/dox_meeting_001/blocks/"), method == "POST" {
                docBlockWrites.withLock { $0 += 1 }
                let data = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                let children = json["children"] as? [[String: Any]] ?? []
                let created = children.enumerated().map { idx, _ in ["block_id": "blk_\(idx)"] }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["children": created]]
                )
            }
            throw IntegrationError.invalidURL("Unhandled mock path: \(method) \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let utc = TimeZone(secondsFromGMT: 0)!
        let docArchive = FeishuDocArchive(
            authClient: authClient,
            rootFolderToken: "https://example.feishu.cn/wiki/wikcnRootNodeToken001",
            session: session,
            timeZone: utc,
            cacheLookup: { key in stateLock.withLock { $0[key] } },
            cacheStore: { key, value in stateLock.withLock { $0[key] = value } }
        )

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 29
        comps.hour = 10
        comps.minute = 0
        comps.timeZone = utc
        let recordedAt = Calendar(identifier: .gregorian).date(from: comps)!

        let artifact = MeetingArtifact(
            recordingID: "rec-wiki-1",
            title: "知识库归档测试",
            category: .meeting,
            recordedAt: recordedAt,
            duration: 120,
            summary: "测试摘要",
            actionItems: [],
            decisions: [],
            keyTopics: [],
            cleanedTranscript: [],
            rawTranscript: []
        )

        let record = try await docArchive.archive(artifact: artifact)
        #expect(record.targetID == "feishu_doc")
        #expect(record.externalID == "dox_meeting_001")
        #expect(record.location == "https://example.feishu.cn/wiki/node_meeting_001")
        #expect(monthNodeCreateCount.withLock { $0 } == 1)
        #expect(docBlockWrites.withLock { $0 } > 0)

        // Second run should hit month-node cache and NOT create another 2026-12 node
        _ = try await docArchive.archive(artifact: artifact)
        #expect(monthNodeCreateCount.withLock { $0 } == 1)
    }

    @Test func docArchiveRejectsInvalidURLAndTranslatesFriendlyErrors() async throws {
        let calledAPI = OSAllocatedUnfairLock(initialState: false)
        let invalidSession = MockURLProtocol.makeSession { request in
            calledAPI.withLock { $0 = true }
            throw IntegrationError.invalidURL("Should not call API for invalid URL")
        }
        let invalidAuth = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: invalidSession)
        let invalidArchive = FeishuDocArchive(
            authClient: invalidAuth,
            rootFolderToken: "https://example.feishu.cn/docx/doxcnInvalid",
            session: invalidSession
        )
        do {
            try await invalidArchive.validateConfig()
            Issue.record("Expected invalid URL to throw invalidConfiguration")
        } catch let error as IntegrationError {
            if case let .invalidConfiguration(msg) = error {
                #expect(msg.contains("不支持"))
            } else {
                Issue.record("Unexpected error: \(error)")
            }
        }
        #expect(calledAPI.withLock { $0 } == false)

        let err1061002 = FeishuDocArchive.friendlyAPIError(code: 1061002, message: "params error.")
        #expect(err1061002.errorDescription?.contains("1061002") == true)
        #expect(err1061002.errorDescription?.contains("参数错误") == true)

        let err131006 = FeishuDocArchive.friendlyAPIError(code: 131006, message: "permission denied")
        #expect(err131006.errorDescription?.contains("wiki:wiki") == true)
        #expect(err131006.errorDescription?.contains("131006") == true)
    }

    @Test func docArchiveDeletesDefaultEmptyCalloutChildOnlyAfterAppendingRealChildren() async throws {
        struct DeleteRange: Sendable, Equatable {
            let start: Int?
            let end: Int?
        }
        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        let deletePayloads = OSAllocatedUnfairLock<[DeleteRange]>(initialState: [])
        let calloutCounter = OSAllocatedUnfairLock<Int>(initialState: 0)

        let session = MockURLProtocol.makeSession { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""

            if path == "/open-apis/auth/v3/tenant_access_token/internal" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "tenant_access_token": "t-callout", "expire": 7200]
                )
            }
            if path == "/open-apis/drive/v1/files", method == "GET" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["files": [], "has_more": false]]
                )
            }
            if path == "/open-apis/drive/v1/files/create_folder", method == "POST" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["token": "fld_callout_month"]]
                )
            }
            if path == "/open-apis/docx/v1/documents", method == "POST" {
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["document": ["document_id": "dox_callout"]]]
                )
            }
            if path.contains("/children/batch_delete"), method == "DELETE" {
                events.withLock { $0.append("DELETE \(path)") }
                if let bodyData = MockURLProtocol.requestBodyData(from: request),
                   let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                    let range = DeleteRange(
                        start: json["start_index"] as? Int,
                        end: json["end_index"] as? Int
                    )
                    deletePayloads.withLock { $0.append(range) }
                }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["document_revision_id": 2]]
                )
            }
            if path.contains("/open-apis/docx/v1/documents/dox_callout/blocks/"), method == "POST" {
                let bodyData = MockURLProtocol.requestBodyData(from: request)!
                let json = try JSONSerialization.jsonObject(with: bodyData) as! [String: Any]
                let children = json["children"] as? [[String: Any]] ?? []
                var created: [[String: Any]] = []
                for (idx, block) in children.enumerated() {
                    if let bt = block["block_type"] as? Int, bt == 19 {
                        let num = calloutCounter.withLock { c -> Int in
                            c += 1
                            return c
                        }
                        let calloutID = "callout_\(num)"
                        events.withLock { $0.append("CREATE_CALLOUT \(calloutID)") }
                        created.append([
                            "block_id": calloutID,
                            "children": ["blk_default_empty"],
                        ])
                    } else {
                        created.append(["block_id": "blk_\(idx)"])
                    }
                }
                if path.contains("/blocks/callout_") {
                    events.withLock { $0.append("APPEND_TO \(path)") }
                }
                return try MockURLProtocol.jsonResponse(
                    url: request.url!,
                    jsonObject: ["code": 0, "msg": "ok", "data": ["children": created]]
                )
            }
            throw IntegrationError.invalidURL("Unhandled mock path: \(method) \(path)")
        }

        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let docArchive = FeishuDocArchive(
            authClient: authClient,
            rootFolderToken: "fld_root",
            session: session,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            rateLimitRetryDelaySeconds: 0
        )

        let artifact = MeetingArtifact(
            recordingID: "rec-callout-1",
            title: "Callout 空行测试",
            category: .meeting,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 120,
            summary: "1）第一条摘要。",
            cleanedTranscript: [],
            rawTranscript: []
        )

        _ = try await docArchive.archive(artifact: artifact)

        let recordedEvents = events.withLock { $0 }
        for calloutID in ["callout_1", "callout_2"] {
            let appendIdx = recordedEvents.firstIndex { $0.contains("APPEND_TO") && $0.contains(calloutID) }
            let deleteIdx = recordedEvents.firstIndex { $0.contains("DELETE") && $0.contains("\(calloutID)/children/batch_delete") }
            #expect(appendIdx != nil)
            #expect(deleteIdx != nil)
            #expect(appendIdx! < deleteIdx!)
        }

        let payloads = deletePayloads.withLock { $0 }
        #expect(payloads.count == 2)
        for payload in payloads {
            #expect(payload.start == 0)
            #expect(payload.end == 1)
        }
    }

    @Test("FeishuDocArchive requires AI summary and rejects local-only artifacts")
    func docArchiveRejectsArtifactWithoutAISummary() async throws {
        let session = MockURLProtocol.makeSession { request in
            throw IntegrationError.invalidURL("Should not hit Feishu API when hasAISummary is false: \(request.url!)")
        }
        let authClient = FeishuAuthClient(appID: "cli_1", appSecret: "sec_1", session: session)
        let docArchive = FeishuDocArchive(
            authClient: authClient,
            rootFolderToken: "fld_root",
            session: session
        )
        #expect(docArchive.requiresAISummary == true)

        let artifact = MeetingArtifact(
            recordingID: "rec-no-ai",
            title: "纯本地转写",
            category: .personalNote,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 30,
            summary: "仅本地转写模式",
            cleanedTranscript: [],
            rawTranscript: [],
            hasAISummary: false
        )

        do {
            _ = try await docArchive.archive(artifact: artifact)
            Issue.record("Expected FeishuDocArchive.archive to throw invalidConfiguration for hasAISummary == false")
        } catch let error as IntegrationError {
            if case .invalidConfiguration = error {
                // expected
            } else {
                Issue.record("Unexpected IntegrationError: \(error)")
            }
        }
    }
}
