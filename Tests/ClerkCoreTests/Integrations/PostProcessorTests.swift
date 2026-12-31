import Foundation
import os
import Testing
@testable import ClerkCore

@Suite("Integrations: PostProcessors")
struct IntegrationsPostProcessorTests {
    @Test func workflowPostProcessorRunsFourStagePrimitivePipelineWithGlossaryAndMerging() async throws {
        let stages = OSAllocatedUnfairLock<[String]>(initialState: [])
        let recordedExchanges = OSAllocatedUnfairLock<[LLMDebugExchange]>(initialState: [])
        let sawGlossaryInStage1 = OSAllocatedUnfairLock<Bool>(initialState: false)
        let sawCustomSummaryPrompt = OSAllocatedUnfairLock<Bool>(initialState: false)
        let sawUnifiedSpeakerInSummary = OSAllocatedUnfairLock<Bool>(initialState: false)

        let session = MockURLProtocol.makeSession { request in
            let bodyData = MockURLProtocol.requestBodyData(from: request)!
            let json = try JSONSerialization.jsonObject(with: bodyData) as! [String: Any]
            let messages = json["messages"] as? [[String: Any]] ?? []
            let systemPrompt = messages.first?["content"] as? String ?? ""
            let userContent = messages.last?["content"] as? String ?? ""
            let responseFormat = json["response_format"] as? [String: Any]
            let jsonSchema = responseFormat?["json_schema"] as? [String: Any]
            let schemaName = jsonSchema?["name"] as? String

            let replyContent: String
            if schemaName == "stage1_asr_edits" {
                stages.withLock { $0.append("stage1_asr_edits") }
                #expect(userContent.contains("[#0 "))
                #expect(!userContent.contains("SPEAKER_"))
                if systemPrompt.contains("数据中台") && systemPrompt.contains("指标口径") {
                    sawGlossaryInStage1.withLock { $0 = true }
                }
                replyContent = """
                {
                  "globalReplacements": [
                    {"from": "星云网管", "to": "星云网关", "reason": "同音术语"},
                    {"from": "数据中台", "to": "普通中台", "reason": "应被用户词表保护"},
                    {"from": "指标口径", "to": "统计口径", "reason": "应被用户词表保护"}
                  ],
                  "segmentEdits": [
                    {"segId": 0, "op": "replace", "target": "O T T", "replacement": "OTT"},
                    {"segId": 2, "op": "delete", "target": "那个那个", "replacement": ""},
                    {"segId": 3, "op": "drop", "target": "", "replacement": ""}
                  ]
                }
                """
            } else if schemaName == "stage2_speaker_roles" {
                stages.withLock { $0.append("stage2_speaker_roles") }
                #expect(userContent.contains("星云网关"))
                #expect(!userContent.contains("星云网管"))
                replyContent = """
                {
                  "speakerMappings": [
                    {"speakerId": "S0", "canonicalGroup": "G1", "inferredName": "王经理", "roleDescription": "主导讨论"},
                    {"speakerId": "S1", "canonicalGroup": "G1", "inferredName": "王经理", "roleDescription": "与 S0 声纹误拆"},
                    {"speakerId": "S2", "canonicalGroup": "G2", "inferredName": "李工", "roleDescription": "技术评审"}
                  ],
                  "mergeNotes": "归并 S0/S1 为王经理。"
                }
                """
            } else if schemaName == "stage3_merge_rules" {
                stages.withLock { $0.append("stage3_merge_rules") }
                replyContent = """
                {
                  "reassign": [
                    {"turnIds": [1], "toGroup": "G1", "reason": "半句续接"}
                  ],
                  "drop": [],
                  "merge": [
                    {"turnIds": [0, 1, 2], "reason": "合并同一人连续论述"}
                  ]
                }
                """
            } else {
                stages.withLock { $0.append("stage4_meeting_summary") }
                if systemPrompt.contains("自定义汇总提示词") {
                    sawCustomSummaryPrompt.withLock { $0 = true }
                }
                if userContent.contains("王经理") && !userContent.contains("王经理（S0/S1）") && userContent.contains("星云网关") && userContent.contains("数据中台") {
                    sawUnifiedSpeakerInSummary.withLock { $0 = true }
                }
                replyContent = """
                ===META===
                {
                  "category": "meeting",
                  "title": "Q4 发布与数据中台评审",
                  "keyTopics": ["发布", "星云网关", "数据中台"],
                  "summary": "1. S0/S1对齐发布节奏。2. 确认星云网关与数据中台边界。",
                  "actionItems": [
                    {"description": "完成集成测试", "owner": "张三（S2）", "due": "周五"}
                  ],
                  "decisions": ["王经理（S0/S1）确认下周一正式发布"]
                }

                ===DISCUSSION===
                ### 1. 发布节奏与数据中台边界 `[00:00 - 02:30]`
                - **核心结论**：保留数据中台定义，星云网关按唯一事实源推进（S0补充）。
                - **分工**：张三负责周五前完成集成测试。
                """
            }

            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "choices": [
                        ["message": ["content": replyContent]]
                    ],
                    "usage": [
                        "prompt_tokens": 1000,
                        "completion_tokens": 250,
                        "total_tokens": 1250,
                        "prompt_cache_hit_tokens": 200,
                    ],
                ]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "gpt-4o-mini",
            session: session,
            onExchange: { exchange in
                recordedExchanges.withLock { $0.append(exchange) }
            }
        )

        let processor = WorkflowPostProcessor(
            client: client,
            chunkCharacterLimit: 5000,
            maxConcurrentChunks: 2,
            summaryPrompt: "自定义汇总提示词",
            domainGlossary: ["数据中台", "指标口径"]
        )

        let segments: [SpeakerSegment] = [
            SpeakerSegment(start: 0, end: 8, speaker: "SPEAKER_00", text: "今天讨论 O T T 和星云网管。"),
            SpeakerSegment(start: 8.5, end: 9.2, speaker: "SPEAKER_02", text: "能强"),
            SpeakerSegment(start: 10, end: 18, speaker: "SPEAKER_01", text: "重点是那个那个下周一发布。"),
            SpeakerSegment(start: 20, end: 22, speaker: "SPEAKER_02", text: "滋啦杂音"),
            SpeakerSegment(start: 23, end: 28, speaker: "SPEAKER_00", text: "还有数据中台与指标口径边界。"),
            SpeakerSegment(start: 28.5, end: 29.2, speaker: "SPEAKER_02", text: "可以"),
            SpeakerSegment(start: 30, end: 36, speaker: "SPEAKER_00", text: "那我们按这个节奏推进。"),
        ]

        let transcript = AlignedTranscript(
            audio: "meeting.wav",
            duration: 40,
            language: "zh",
            segments: segments
        )
        let context = RecordingContext(
            recordingID: "rec-1",
            sourceTitle: "原始标题",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 40,
            sourceID: "src-1"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)

        #expect(artifact.title == "Q4 发布与数据中台评审")
        #expect(artifact.category == .meeting)
        #expect(artifact.summary.contains("王经理对齐发布节奏"))
        #expect(!artifact.summary.contains("S0"))
        #expect(!artifact.summary.contains("S1"))
        #expect(artifact.actionItems == [ActionItem(description: "完成集成测试", owner: "张三", due: "周五")])
        #expect(artifact.decisions == ["王经理确认下周一正式发布"])
        #expect(artifact.keyTopics == ["发布", "星云网关", "数据中台"])
        #expect(artifact.summaryDiscussionMarkdown?.contains("### 1. 发布节奏与数据中台边界") == true)
        #expect(artifact.summaryDiscussionMarkdown?.contains("（S0") == false)
        #expect(artifact.organizedSections.isEmpty)

        // S0/S1 unified, short noise shard '能强' absorbed into G1, meaningful short reply '可以' preserved as S2!
        #expect(artifact.cleanedTranscript.count == 3)
        let mergedText = artifact.cleanedTranscript[0].text
        #expect(artifact.cleanedTranscript[0].speaker == "王经理（S0/S1）")
        #expect(mergedText.contains("OTT"))
        #expect(mergedText.contains("星云网关"))
        #expect(!mergedText.contains("星云网管"))
        #expect(mergedText.contains("能强"))
        #expect(mergedText.contains("数据中台"))
        #expect(!mergedText.contains("普通中台"))
        #expect(mergedText.contains("指标口径"))
        #expect(!mergedText.contains("统计口径"))
        #expect(!mergedText.contains("那个那个"))
        #expect(!mergedText.contains("滋啦杂音"))
        #expect(artifact.cleanedTranscript[1].speaker == "李工（S2）")
        #expect(artifact.cleanedTranscript[1].text == "可以")
        #expect(artifact.cleanedTranscript[2].speaker == "王经理（S0/S1）")

        #expect(artifact.correctionNotes?.contains("声纹归并") == true)
        #expect(artifact.correctionNotes?.contains("星云网管->星云网关") == true)
        #expect(artifact.correctionNotes?.contains("确定性夹心碎词回吸 1 处") == true)

        #expect(sawGlossaryInStage1.withLock { $0 })
        #expect(sawCustomSummaryPrompt.withLock { $0 })
        #expect(sawUnifiedSpeakerInSummary.withLock { $0 })

        let stageList = stages.withLock { $0 }
        #expect(stageList == ["stage1_asr_edits", "stage2_speaker_roles", "stage4_meeting_summary"])
    }

    @Test func openAIClientRetriesOnceOnTransientDecodingError() async throws {
        let attempts = OSAllocatedUnfairLock<Int>(initialState: 0)
        let session = MockURLProtocol.makeSession { request in
            let current = attempts.withLock { n -> Int in
                n += 1
                return n
            }
            if current == 1 {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data("not-json-gateway-hiccup".utf8))
            }
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "choices": [["message": ["content": "ok-after-retry"]]]
                ]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "gpt-4o-mini",
            session: session,
            maxRetries: 2,
            baseRetryDelaySeconds: 0.01
        )
        let reply = try await client.completeChat(messages: [ChatMessage(role: "user", content: "hi")])
        #expect(reply == "ok-after-retry")
        #expect(attempts.withLock { $0 } == 2)
    }

    @Test func transcriptCompressorMapsSpeakersRemovesFillersAndCollapsesStutters() {
        let raw = [
            SpeakerSegment(start: 0, end: 5, speaker: "SPEAKER_00", text: "把把把这个方案确定下来。"),
            SpeakerSegment(start: 5.1, end: 5.5, speaker: "SPEAKER_01", text: "嗯。"),
            SpeakerSegment(start: 6.0, end: 10.0, speaker: "SPEAKER_00", text: "然后我们推进那个那个那个合同。"),
            SpeakerSegment(start: 11.0, end: 14.0, speaker: "SPEAKER_02", text: "好的没问题。"),
        ]

        let compressed = TranscriptCompressor.compress(raw)
        #expect(compressed.speakerMap["SPEAKER_00"] == "S0")
        #expect(compressed.speakerMap["SPEAKER_02"] == "S1")
        #expect(compressed.segments.count == 2)
        #expect(compressed.segments[0].text == "把这个方案确定下来。然后我们推进那个合同。")
        #expect(compressed.segments[1].speaker == "S1")
        #expect(TranscriptCompressor.formatCompactLine(compressed.segments[0]).hasPrefix("[00:00]S0:"))
    }

    @Test func transcriptCompressorPreservesShortReplyAndWritesLogDebugFile() {
        let raw = [
            SpeakerSegment(start: 0, end: 5, speaker: "SPEAKER_00", text: "这样画行不行嘛？"),
            SpeakerSegment(start: 5.1, end: 5.4, speaker: "SPEAKER_01", text: "可以啊。"),
            SpeakerSegment(start: 5.6, end: 10.0, speaker: "SPEAKER_00", text: "那我们按这个推进。"),
        ]

        let compressed = TranscriptCompressor.compress(raw)
        #expect(compressed.segments.count == 3)
        #expect(compressed.segments[1].text == "可以啊。")
        #expect(compressed.formatDebugLog().contains("=== 04 LLM 输入清洗与压缩日志 ==="))
        #expect(compressed.formatDebugLog().contains("S0 <- SPEAKER_00"))
    }

    @Test func parsersHandleProofreadSummaryAndLegacyFormats() {
        let proofreadRaw = """
        ===TRANSCRIPT===
        @S0[00:05-00:18]: 第一行内容
        第二行补充
        @S1[00:20-00:25]：好的。

        ===CLUES===
        - 说话人线索: S0=主讲人
        """
        let parsedProofread = ProofreadTranscriptParser.parse(proofreadRaw)
        #expect(parsedProofread.turns.count == 2)
        #expect(parsedProofread.turns[0].speaker == "S0")
        #expect(parsedProofread.turns[0].timeRange == "00:05-00:18")
        #expect(parsedProofread.turns[0].content == "第一行内容\n第二行补充")
        #expect(parsedProofread.clues.contains("S0=主讲人"))

        let summaryRaw = """
        ===META===
        ```json
        {"category":"meeting","title":"评审"}
        ```
        ===DISCUSSION===
        ### 1. 议题一 `[00:00 - 01:00]`
        - 要点 A
        """
        let parsedSummary = MeetingSummaryResponseParser.parse(summaryRaw)
        #expect(parsedSummary.metaJSON.contains("\"title\":\"评审\""))
        #expect(parsedSummary.discussionMarkdown.contains("### 1. 议题一"))

        let legacyRaw = """
        ===DIALOGUE===
        ## 开场说明 | 00:00-02:30
        @S0[00:05]: 第一行内容
        ===NOTES===
        - 要点: 开场对齐目标
        """
        let legacy = LightweightDialogueParser.parse(legacyRaw)
        #expect(legacy.sections.count == 1)
        #expect(legacy.notes == "- 要点: 开场对齐目标")
    }

    @Test func passthroughPostProcessorPreservesTranscriptWithoutNetwork() async throws {
        let processor = PassthroughPostProcessor()
        let segments = [
            SpeakerSegment(start: 0, end: 5, speaker: "A", text: "第一句"),
            SpeakerSegment(start: 6, end: 10, speaker: "B", text: "第二句"),
        ]
        let transcript = AlignedTranscript(audio: "a.wav", duration: 10, language: "zh", segments: segments)
        let context = RecordingContext(
            recordingID: "rec-local",
            sourceTitle: "本地备忘",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 10,
            sourceID: "src-local"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)
        #expect(artifact.title == "本地备忘")
        #expect(artifact.category == RecordingCategory.meeting)
        #expect(artifact.cleanedTranscript == segments)
        #expect(artifact.rawTranscript == segments)
        #expect(artifact.actionItems.isEmpty)
        #expect(artifact.decisions.isEmpty)
        #expect(artifact.hasAISummary == false)

        // Legacy JSON without `hasAISummary` falls back based on the local-only summary prefix
        let legacyJSON = """
        {
          "recordingID": "rec-legacy",
          "title": "旧版记录",
          "category": "personalNote",
          "recordedAt": 0,
          "duration": 10,
          "summary": "仅本地转写模式（未调用远端 AI）。内容节选：测试",
          "cleanedTranscript": [],
          "rawTranscript": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(MeetingArtifact.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.hasAISummary == false)
    }

    @Test func workflowStage2ReceivesGlossaryAndArchiveContextAndEvidenceStaysOutOfRoleDescription() async throws {
        let tempArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-wf-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempArchive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempArchive) }

        let historyDoc = """
        # 历史评审会
        ## 一、基本信息
        - 林敏（老林）：核心项目负责人
        ## 三、主题讨论精要
        SHOULD_NOT_BE_INCLUDED
        """
        try historyDoc.write(to: tempArchive.appendingPathComponent("history.md"), atomically: true, encoding: .utf8)

        let capturedBodies = OSAllocatedUnfairLock(initialState: [String]())
        let session = MockURLProtocol.makeSession { request in
            let body = MockURLProtocol.requestBodyData(from: request).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            capturedBodies.withLock { $0.append(body) }
            let json: [String: Any]
            if body.contains("stage1_asr_edits") {
                json = [
                    "choices": [["message": ["content": #"{"globalReplacements":[],"segmentEdits":[]}"#]]]
                ]
            } else if body.contains("stage2_speaker_roles") {
                let stage2 = #"""
                {
                  "speakerMappings": [
                    {
                      "speakerId": "S0",
                      "canonicalGroup": "G1",
                      "evidence": "第0段被称呼为老林，对照参考词表确认为林敏",
                      "inferredName": "林敏（老林）",
                      "roleDescription": "核心项目负责人（S0在第0段被称呼“老林”，对照参考词表确认）。"
                    }
                  ],
                  "mergeNotes": "S0依据称呼确认老林。"
                }
                """#
                json = ["choices": [["message": ["content": stage2]]]]
            } else if body.contains("stage3_merge_rules") {
                json = ["choices": [["message": ["content": #"{"reassign":[],"drop":[],"merge":[]}"#]]]]
            } else {
                let stage4 = """
                ===META===
                {"category":"oneOnOne","title":"周会","keyTopics":["周会"],"summary":"1. 林敏（老林）（S0）确认推进。","actionItems":[{"description":"由S0跟进方案","owner":"林敏（老林）（S0）","due":null}],"decisions":["确认由S0负责"]}
                ===DISCUSSION===
                ### 1. 讨论 `[00:00 - 00:05]`
                - S0 提出推进计划。
                """
                json = ["choices": [["message": ["content": stage4]]]]
            }
            return try MockURLProtocol.jsonResponse(url: request.url!, jsonObject: json)
        }

        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://example.com/v1")!,
            apiKey: "sk-test",
            model: "test-model",
            session: session,
            maxRetries: 0
        )
        let processor = WorkflowPostProcessor(
            client: client,
            summaryPrompt: "CUSTOM_SUMMARY_MARKER",
            domainGlossary: ["林敏/老林（核心项目负责人）"],
            archiveDirectoryURL: tempArchive
        )
        let transcript = AlignedTranscript(
            audio: "a.wav",
            duration: 20,
            language: "zh",
            segments: [SpeakerSegment(start: 0, end: 8, speaker: "SPEAKER_00", text: "老林确认推进计划。")]
        )
        let context = RecordingContext(
            recordingID: "rec-wf-shared",
            sourceTitle: "评审",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 20,
            sourceID: "src-wf"
        )

        let artifact = try await processor.process(transcript: transcript, context: context)
        let bodies = capturedBodies.withLock { $0 }
        let stage2BodyRaw = bodies.first { $0.contains("stage2_speaker_roles") } ?? ""
        let stage2Body = stage2BodyRaw.replacingOccurrences(of: "\\/", with: "/")
        #expect(stage2Body.contains("林敏/老林（核心项目负责人）"))
        #expect(stage2Body.contains("历史评审会"))
        #expect(!stage2Body.contains("SHOULD_NOT_BE_INCLUDED"))
        #expect(stage2Body.contains("\"evidence\""))

        #expect(artifact.speakerProfiles.count == 1)
        #expect(artifact.speakerProfiles[0].inferredName == "林敏（老林）")
        #expect(!artifact.speakerProfiles[0].roleDescription.contains("参考词表"))
        #expect(!artifact.summary.contains("S0"))
        #expect(artifact.actionItems.first?.owner == "林敏（老林）")
        #expect(artifact.decisions.first?.contains("S0") == false)
        #expect(artifact.summaryDiscussionMarkdown?.contains("S0") == false)
    }

    @Test func workflowStage4LongRecordingChunkedPathPreservesCustomSummaryPrompt() async throws {
        let capturedBodies = OSAllocatedUnfairLock(initialState: [String]())
        let session = MockURLProtocol.makeSession { request in
            let body = MockURLProtocol.requestBodyData(from: request).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            capturedBodies.withLock { $0.append(body) }
            let json: [String: Any]
            if body.contains("stage1_asr_edits") {
                json = ["choices": [["message": ["content": #"{"globalReplacements":[],"segmentEdits":[]}"#]]]]
            } else if body.contains("stage2_speaker_roles") {
                let stage2 = #"{"speakerMappings":[{"speakerId":"S0","canonicalGroup":"G1","evidence":"无","inferredName":"产品经理","roleDescription":"主持会议。"}],"mergeNotes":""}"#
                json = ["choices": [["message": ["content": stage2]]]]
            } else if body.contains("stage3_merge_rules") {
                json = ["choices": [["message": ["content": #"{"reassign":[],"drop":[],"merge":[]}"#]]]]
            } else if body.contains("meeting_summary_meta") {
                let meta = #"{"category":"meeting","title":"长会议","keyTopics":["长会议"],"summary":"1. 完成评审。","actionItems":[],"decisions":[]}"#
                json = ["choices": [["message": ["content": meta]]]]
            } else {
                json = ["choices": [["message": ["content": "### 1. 议题 `[00:00 - 01:00]`\n- 要点"]]]]
            }
            return try MockURLProtocol.jsonResponse(url: request.url!, jsonObject: json)
        }

        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://example.com/v1")!,
            apiKey: "sk-test",
            model: "test-model",
            session: session,
            maxRetries: 0
        )
        let processor = WorkflowPostProcessor(
            client: client,
            chunkCharacterLimit: 12_000,
            summaryPrompt: "LONG_CUSTOM_PROMPT_TOKEN"
        )
        let longText = String(repeating: "这是一段较长的会议讨论内容用于验证分片摘要逻辑。", count: 22)
        let segments = (0..<80).map { i in
            SpeakerSegment(start: Double(i * 10), end: Double(i * 10 + 9), speaker: "SPEAKER_00", text: longText)
        }
        let transcript = AlignedTranscript(audio: "long.wav", duration: 800, language: "zh", segments: segments)
        let context = RecordingContext(
            recordingID: "rec-long",
            sourceTitle: "长会议",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 800,
            sourceID: "src-long"
        )

        _ = try await processor.process(transcript: transcript, context: context)
        let bodies = capturedBodies.withLock { $0 }
        let chunkedBodies = bodies.filter { $0.contains("精校对话实录：") && !$0.contains("meeting_summary_meta") }
        #expect(!chunkedBodies.isEmpty)
        for body in chunkedBodies {
            #expect(body.contains("LONG_CUSTOM_PROMPT_TOKEN"))
            #expect(body.contains("产品经理"))
        }
    }

    @Test func globalReplacementGuardrailUsesWholeTermPhoneticIndex() {
        let glossary = [
            "周明/周总（负责人）",
            "陈涛/老陈（研发总监）",
            "林敏/老林/林老师（核心项目负责人）",
            "星辰",
            "星辰科技",
            "微纤",
            "云网",
            "洪明",
            "凌飞",
            "苏晓琳",
            "小云飞",
            "陆远",
        ]
        let index = GlossaryPhoneticIndex(glossary: glossary)
        let protectedTerms = index.protectedTerms
        #expect(protectedTerms.contains("周明"))
        #expect(protectedTerms.contains("周总"))
        #expect(protectedTerms.contains("陈涛"))
        #expect(protectedTerms.contains("老陈"))
        #expect(protectedTerms.contains("老林"))
        #expect(protectedTerms.contains("星辰"))
        #expect(protectedTerms.contains("星辰科技"))

        // 2-char glossary terms: 1/2 mismatch blocked (requires >= 2/3, so 2/2)
        #expect(GlobalReplacementGuardrail.validate(from: "星耀", to: "星辰", index: index) == .phoneticallyImplausible)
        #expect(GlobalReplacementGuardrail.validate(from: "智慧", to: "云网", index: index) == .phoneticallyImplausible)
        #expect(GlobalReplacementGuardrail.validate(from: "智慧业务方", to: "云网业务方", index: index) == .phoneticallyImplausible)
        #expect(GlobalReplacementGuardrail.validate(from: "红娘", to: "洪明", index: index) == .phoneticallyImplausible)
        #expect(GlobalReplacementGuardrail.validate(from: "我家属", to: "凌飞", index: index) == .phoneticallyImplausible)

        // 3-char & 4-char glossary terms: unified >= 2/3 threshold without special-case exemptions
        #expect(GlobalReplacementGuardrail.validate(from: "石晓琳", to: "苏晓琳", index: index) == nil)
        #expect(GlobalReplacementGuardrail.validate(from: "云飞", to: "小云飞", index: index) == nil)
        #expect(GlobalReplacementGuardrail.validate(from: "大明琳", to: "苏晓琳", index: index) == .phoneticallyImplausible)
        #expect(GlobalReplacementGuardrail.validate(from: "北辰科技", to: "星辰科技", index: index) == nil)
        #expect(GlobalReplacementGuardrail.validate(from: "北京科技", to: "星辰科技", index: index) == .phoneticallyImplausible)

        // Blocked: anchored segmentEdits.replace pulling another name into a glossary term
        #expect(
            GlobalReplacementGuardrail.validateSegmentReplace(
                target: "我们对外介绍星耀",
                replacement: "我们对外介绍星辰",
                index: index
            ) == .phoneticallyImplausible
        )
        #expect(
            GlobalReplacementGuardrail.validateSegmentReplace(
                target: "面对星辰、面对星耀",
                replacement: "面对星辰、面对星辰",
                index: index
            ) == .phoneticallyImplausible
        )

        // Allowed: anchored segmentEdits.replace for non-glossary semantic fixes or already-present glossary terms
        #expect(
            GlobalReplacementGuardrail.validateSegmentReplace(
                target: "通知智慧业务方",
                replacement: "通知知会业务方",
                index: index
            ) == nil
        )
        #expect(
            GlobalReplacementGuardrail.validateSegmentReplace(
                target: "星辰的失血模型",
                replacement: "星辰的贫血模型",
                index: index
            ) == nil
        )
        #expect(
            GlobalReplacementGuardrail.validateSegmentReplace(
                target: "微微信",
                replacement: "微信",
                index: index
            ) == nil
        )

        // Blocked: expanded glossary protected sub-terms
        #expect(GlobalReplacementGuardrail.validate(from: "周总", to: "朱总", index: index) == .protectedTerm)
        #expect(GlobalReplacementGuardrail.validate(from: "老陈", to: "老程", index: index) == .protectedTerm)

        // Blocked: invalid rules
        #expect(GlobalReplacementGuardrail.validate(from: "单", to: "单据", index: index) == .invalid)
        #expect(GlobalReplacementGuardrail.validate(from: "一样", to: "一样", index: index) == .invalid)
        #expect(GlobalReplacementGuardrail.validate(from: "错误", to: "", index: index) == .invalid)

        // Allowed: non-glossary semantic ASR corrections
        let allowedNonGlossary: [(String, String)] = [
            ("失血", "贫血"),
            ("冷死", "枚举"),
            ("盖奶", "盖章"),
            ("汉报", "饭碗"),
            ("查看餐厅", "查看详情"),
            ("星云网管", "星云网关"),
            ("女主任", "吕主任"),
            ("符号", "服务号"),
            ("文书", "孙文书"),
            ("V6. 5", "V6.5"),
            ("克勒克", "Clerk"),
        ]
        for (from, to) in allowedNonGlossary {
            #expect(
                GlobalReplacementGuardrail.validate(from: from, to: to, index: index) == nil,
                "Expected non-glossary fix '\(from)' -> '\(to)' to be allowed"
            )
        }

        // Allowed: legitimate homophone/near-homophone fixes targeting glossary terms
        let allowedGlossaryFixes: [(String, String)] = [
            ("星晨", "星辰"),
            ("微仙", "微纤"),
            ("云旺", "云网"),
            ("洪名", "洪明"),
            ("林飞", "凌飞"),
            ("陆元", "陆远"),
        ]
        for (from, to) in allowedGlossaryFixes {
            #expect(
                GlobalReplacementGuardrail.validate(from: from, to: to, index: index) == nil,
                "Expected homophonic fix '\(from)' -> '\(to)' to be allowed"
            )
        }
    }

    @Test func archiveSnapshotStripsLinksAndSpeakerIDsAndExcludesCurrentRecordingAndDeduplicates() throws {
        let tempArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-snap-clean-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempArchive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempArchive) }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let currentDate = formatter.date(from: "2026-12-31 09:29")!

        let currentDoc = """
        # 当前录音旧纪要
        > 完整精校对话实录：[旧纪要_对话实录.md](./%E6%97%A7%E7%BA%AA%E8%A6%81_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)
        ## 一、基本信息
        - **原始录音**：`录音 4`
        - **录制时间**：2026-12-31 09:29
        - **角色标注**：
          - **SHOULD_EXCLUDE_SELF（原 `S0/S3`）**：旧错误标注
        """
        try currentDoc.write(to: tempArchive.appendingPathComponent("self.md"), atomically: true, encoding: .utf8)

        let dupOldURL = tempArchive.appendingPathComponent("other_old.md")
        let dupOldDoc = """
        # 其他会议旧版
        - **原始录音**：`录音 2`
        - **录制时间**：2026-12-28 10:01
        - **角色标注**：
          - **SHOULD_DEDUP_OLD（原 `S1`）**：旧版本
        """
        try dupOldDoc.write(to: dupOldURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: dupOldURL.path
        )

        let dupNewURL = tempArchive.appendingPathComponent("other_new.md")
        let dupNewDoc = """
        # 其他会议新版
        > 完整精校对话实录：[很长链接.md](./%E5%BE%88%E9%95%BF%E9%93%BE%E6%8E%A5_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)

        ## 一、基本信息
        - **原始录音**：`录音 2`
        - **录制时间**：2026-12-28 10:01
        - **角色标注**：
          - **陈工（原 `S0/S2`）**：复盘主讲人
          - **苏晓琳（原 `S6`）**：运营负责人
        ## 三、主题讨论精要
        HIDDEN_DISCUSSION
        """
        try dupNewDoc.write(to: dupNewURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: dupNewURL.path
        )

        let snapshot = PostProcessingKnowledgeContext.buildArchiveSnapshotMarkdown(
            from: tempArchive,
            maxFiles: 8,
            maxTotalChars: 4_500,
            perFileLimit: 750,
            excludingSourceTitle: "录音 4",
            excludingRecordedAt: currentDate
        )
        let text = try #require(snapshot)
        #expect(!text.contains("SHOULD_EXCLUDE_SELF"))
        #expect(!text.contains("SHOULD_DEDUP_OLD"))
        #expect(!text.contains("%E5%BE%88%E9%95%BF"))
        #expect(!text.contains("原 `S0/S2`"))
        #expect(!text.contains("原 `S6`"))
        #expect(!text.contains("HIDDEN_DISCUSSION"))
        #expect(text.contains("陈工"))
        #expect(text.contains("苏晓琳"))
    }

    @Test func workflowPromptsEnforceThirdPersonAndPhoneticGuardrailsAndRejectBadGlobalRules() async throws {
        let capturedBodies = OSAllocatedUnfairLock(initialState: [String]())
        let session = MockURLProtocol.makeSession { request in
            let body = MockURLProtocol.requestBodyData(from: request).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            capturedBodies.withLock { $0.append(body) }
            let json: [String: Any]
            if body.contains("stage1_asr_edits") {
                json = [
                    "choices": [["message": ["content": #"{"globalReplacements":[{"from":"星耀","to":"星辰","reason":"bad"},{"from":"智慧","to":"云网","reason":"bad"},{"from":"周总","to":"朱总","reason":"protected"},{"from":"微仙","to":"微纤","reason":"homophone"}],"segmentEdits":[]}"#]]]
                ]
            } else if body.contains("stage2_speaker_roles") {
                let stage2 = #"{"speakerMappings":[{"speakerId":"S0","canonicalGroup":"G1","evidence":"无直接交互归属","inferredName":"产品经理","roleDescription":"负责评审。"}],"mergeNotes":""}"#
                json = ["choices": [["message": ["content": stage2]]]]
            } else if body.contains("stage3_merge_rules") {
                json = ["choices": [["message": ["content": #"{"reassign":[],"drop":[],"merge":[]}"#]]]]
            } else {
                let stage4 = """
                ===META===
                {"category":"meeting","title":"校验测试","keyTopics":["校验"],"summary":"1. 完成校验。","actionItems":[],"decisions":[]}
                ===DISCUSSION===
                ### 1. 议题 `[00:00 - 00:05]`
                - 要点
                """
                json = ["choices": [["message": ["content": stage4]]]]
            }
            return try MockURLProtocol.jsonResponse(url: request.url!, jsonObject: json)
        }

        let client = OpenAICompatibleClient(
            baseURL: URL(string: "https://example.com/v1")!,
            apiKey: "sk-test",
            model: "test-model",
            session: session,
            maxRetries: 0
        )
        let processor = WorkflowPostProcessor(
            client: client,
            domainGlossary: ["周明/周总（负责人）", "星辰", "微纤", "云网"]
        )
        let transcript = AlignedTranscript(
            audio: "a.wav",
            duration: 20,
            language: "zh",
            segments: [SpeakerSegment(start: 0, end: 8, speaker: "SPEAKER_00", text: "星耀智慧微仙周总都要确认。")]
        )
        let context = RecordingContext(
            recordingID: "rec-guard-test",
            sourceTitle: "校验",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 20,
            sourceID: "src-guard"
        )
        let artifact = try await processor.process(transcript: transcript, context: context)
        let text = artifact.cleanedTranscript.map(\.text).joined(separator: " ")
        #expect(text.contains("星耀"))
        #expect(text.contains("智慧"))
        #expect(text.contains("周总"))
        #expect(text.contains("微纤"))
        #expect(!text.contains("微仙"))
        #expect(!text.contains("星辰"))
        #expect(!text.contains("云网"))

        let bodies = capturedBodies.withLock { $0 }
        let s1 = bodies.first { $0.contains("stage1_asr_edits") } ?? ""
        let s2 = bodies.first { $0.contains("stage2_speaker_roles") } ?? ""
        let s1System = ((try? JSONSerialization.jsonObject(with: Data(s1.utf8)) as? [String: Any])?["messages"] as? [[String: Any]])?
            .first { ($0["role"] as? String) == "system" }?["content"] as? String ?? ""
        #expect(s1System.contains("原文优先") && s1System.contains("segmentEdits"))
        #expect(!s1System.contains("星耀"))
        #expect(s2.contains("区分「发言人」与「对话中被提及的对象」") && s2.contains("宁缺毋滥"))
    }

    @Test func workflowAppliesStageThinkingModesDropGuardrailsAndStage3FastSkip() async throws {
        let capturedByStage = OSAllocatedUnfairLock<[(name: String, data: Data)]>(initialState: [])
        let session = MockURLProtocol.makeSession { request in
            let data = MockURLProtocol.requestBodyData(from: request)!
            let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let schemaName = ((obj["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["name"] as? String ?? "stage4"
            capturedByStage.withLock { $0.append((schemaName, data)) }

            let reply: String
            switch schemaName {
            case "stage1_asr_edits":
                reply = #"""
                {
                  "globalReplacements": [],
                  "segmentEdits": [
                    {"segId": 0, "op": "drop", "target": "", "replacement": ""},
                    {"segId": 1, "op": "drop", "target": "", "replacement": ""},
                    {"segId": 2, "op": "drop", "target": "", "replacement": ""}
                  ]
                }
                """#
            case "stage2_speaker_roles":
                reply = #"""
                {
                  "speakerMappings": [
                    {"speakerId": "S0", "canonicalGroup": "G1", "evidence": "无", "inferredName": "主讲人", "roleDescription": "主讲。"},
                    {"speakerId": "S1", "canonicalGroup": "G2", "evidence": "无", "inferredName": "参会人", "roleDescription": "提问。"}
                  ],
                  "mergeNotes": ""
                }
                """#
            case "stage3_merge_rules":
                reply = #"""
                {
                  "reassign": [],
                  "drop": [
                    {"turnIds": [0], "reason": "too long / has digit"},
                    {"turnIds": [1], "reason": "short noise"}
                  ],
                  "merge": []
                }
                """#
            default:
                reply = """
                ===META===
                {"category":"meeting","title":"护栏验证","keyTopics":["护栏"],"summary":"1. 保留关键数字。","actionItems":[],"decisions":[]}
                ===DISCUSSION===
                ### 1. 议题 `[00:00 - 00:30]`
                - 要点
                """
            }
            return try MockURLProtocol.jsonResponse(
                url: request.url!,
                jsonObject: [
                    "choices": [["message": ["content": reply], "finish_reason": "stop"]]
                ]
            )
        }

        let client = try OpenAICompatibleClient(
            baseURLString: "https://api.deepseek.com/v1",
            apiKey: "sk-test",
            model: "deepseek-flash",
            session: session,
            maxRetries: 0
        )
        let processor = WorkflowPostProcessor(
            client: client,
            domainGlossary: ["星辰"]
        )
        let segments = [
            SpeakerSegment(start: 0, end: 1.5, speaker: "SPEAKER_00", text: "预算200万"),
            SpeakerSegment(start: 2, end: 3.0, speaker: "SPEAKER_01", text: "呃啊"),
            SpeakerSegment(start: 4, end: 8.0, speaker: "SPEAKER_00", text: "星辰项目需要确认排期。"),
            SpeakerSegment(start: 9, end: 10.0, speaker: "SPEAKER_01", text: "哦哦"),
        ]
        let transcript = AlignedTranscript(audio: "g.wav", duration: 10, language: "zh", segments: segments)
        let context = RecordingContext(
            recordingID: "rec-guard-v3",
            sourceTitle: "护栏",
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 10,
            sourceID: "src-guard"
        )
        let artifact = try await processor.process(transcript: transcript, context: context)
        let joined = artifact.cleanedTranscript.map(\.text).joined(separator: " ")
        #expect(joined.contains("预算200万"))
        #expect(joined.contains("星辰项目需要确认排期"))
        #expect(!joined.contains("呃啊"))
        #expect(joined.contains("哦哦"))

        let calls = try capturedByStage.withLock { $0 }.map { item in
            (name: item.name, body: try JSONSerialization.jsonObject(with: item.data) as! [String: Any])
        }
        let s1 = calls.first { $0.name == "stage1_asr_edits" }?.body
        let s2 = calls.first { $0.name == "stage2_speaker_roles" }?.body
        let s3 = calls.first { $0.name == "stage3_merge_rules" }?.body
        let s4 = calls.first { $0.name == "stage4" }?.body

        #expect((s1?["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect((s2?["thinking"] as? [String: Any])?["type"] as? String == "enabled")
        #expect(s2?["reasoning_effort"] as? String == "low")
        #expect(s3 == nil)
        #expect(s4?["thinking"] == nil)

        // Single-speaker recording must skip Stage 3B completely (0 tokens)
        let singleCalls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let singleSession = MockURLProtocol.makeSession { request in
            let data = MockURLProtocol.requestBodyData(from: request)!
            let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let schemaName = ((obj["response_format"] as? [String: Any])?["json_schema"] as? [String: Any])?["name"] as? String ?? "stage4"
            singleCalls.withLock { $0.append(schemaName) }
            let reply: String
            if schemaName == "stage1_asr_edits" {
                reply = #"{"globalReplacements":[],"segmentEdits":[]}"#
            } else if schemaName == "stage2_speaker_roles" {
                reply = #"{"speakerMappings":[{"speakerId":"S0","canonicalGroup":"G1","evidence":"无","inferredName":"主讲人","roleDescription":"独白。"}],"mergeNotes":""}"#
            } else {
                reply = "===META===\n{\"category\":\"personalNote\",\"title\":\"独白\",\"keyTopics\":[\"独白\"],\"summary\":\"1. 记录。\",\"actionItems\":[],\"decisions\":[]}\n===DISCUSSION===\n### 1. 内容 `[00:00 - 01:00]`\n- 要点"
            }
            return try MockURLProtocol.jsonResponse(url: request.url!, jsonObject: ["choices": [["message": ["content": reply], "finish_reason": "stop"]]])
        }
        let singleClient = try OpenAICompatibleClient(baseURLString: "https://api.deepseek.com/v1", apiKey: "sk-test", model: "deepseek-flash", session: singleSession, maxRetries: 0)
        let singleProcessor = WorkflowPostProcessor(client: singleClient)
        let longMono = String(repeating: "这是一段较长的单人独白内容。", count: 40)
        let singleTranscript = AlignedTranscript(
            audio: "mono.wav",
            duration: 120,
            language: "zh",
            segments: [
                SpeakerSegment(start: 0, end: 50, speaker: "SPEAKER_00", text: longMono),
                SpeakerSegment(start: 70, end: 110, speaker: "SPEAKER_00", text: longMono),
            ]
        )
        _ = try await singleProcessor.process(transcript: singleTranscript, context: context)
        #expect(!singleCalls.withLock { $0 }.contains("stage3_merge_rules"))
    }
}
