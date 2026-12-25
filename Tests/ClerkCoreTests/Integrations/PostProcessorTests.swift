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
                if userContent.contains("王经理（S0/S1）") && userContent.contains("星云网关") && userContent.contains("数据中台") {
                    sawUnifiedSpeakerInSummary.withLock { $0 = true }
                }
                replyContent = """
                ===META===
                {
                  "category": "meeting",
                  "title": "Q4 发布与数据中台评审",
                  "keyTopics": ["发布", "星云网关", "数据中台"],
                  "summary": "1. 对齐发布节奏。2. 确认星云网关与数据中台边界。",
                  "actionItems": [
                    {"description": "完成集成测试", "owner": "张三", "due": "周五"}
                  ],
                  "decisions": ["下周一正式发布"]
                }

                ===DISCUSSION===
                ### 1. 发布节奏与数据中台边界 `[00:00 - 02:30]`
                - **核心结论**：保留数据中台定义，星云网关按唯一事实源推进。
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
            SpeakerSegment(start: 10, end: 18, speaker: "SPEAKER_02", text: "还有数据中台与指标口径边界。"),
            SpeakerSegment(start: 20, end: 28, speaker: "SPEAKER_01", text: "重点是那个那个下周一发布。"),
            SpeakerSegment(start: 30, end: 32, speaker: "SPEAKER_02", text: "滋啦杂音"),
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
        #expect(artifact.actionItems == [ActionItem(description: "完成集成测试", owner: "张三", due: "周五")])
        #expect(artifact.decisions == ["下周一正式发布"])
        #expect(artifact.keyTopics == ["发布", "星云网关", "数据中台"])
        #expect(artifact.summaryDiscussionMarkdown?.contains("### 1. 发布节奏与数据中台边界") == true)
        #expect(artifact.organizedSections.isEmpty)

        // S0/S1 unified, turn 1 reassigned to G1, turn 3 dropped, all merged cleanly into 1 turn!
        #expect(artifact.cleanedTranscript.count == 1)
        let mergedText = artifact.cleanedTranscript[0].text
        #expect(artifact.cleanedTranscript[0].speaker == "王经理（S0/S1）")
        #expect(mergedText.contains("OTT"))
        #expect(mergedText.contains("星云网关"))
        #expect(!mergedText.contains("星云网管"))
        #expect(mergedText.contains("数据中台"))
        #expect(!mergedText.contains("普通中台"))
        #expect(mergedText.contains("指标口径"))
        #expect(!mergedText.contains("统计口径"))
        #expect(!mergedText.contains("那个那个"))
        #expect(!mergedText.contains("滋啦杂音"))

        #expect(artifact.correctionNotes?.contains("声纹归并") == true)
        #expect(artifact.correctionNotes?.contains("星云网管->星云网关") == true)
        #expect(artifact.correctionNotes?.contains("轮次改派 1 处") == true)

        #expect(sawGlossaryInStage1.withLock { $0 })
        #expect(sawCustomSummaryPrompt.withLock { $0 })
        #expect(sawUnifiedSpeakerInSummary.withLock { $0 })

        let stageList = stages.withLock { $0 }
        #expect(stageList == ["stage1_asr_edits", "stage2_speaker_roles", "stage3_merge_rules", "stage4_meeting_summary"])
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
}
