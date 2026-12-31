import Foundation
import Testing
@testable import ClerkCore

@Suite("Integrations: MarkdownDocumentConverter")
struct MarkdownDocumentConverterTests {
    @Test func parsesInlineStylesLinksAndEscapes() {
        let spans = MarkdownDocumentParser.parseInline(
            "普通 **加粗** 和 *斜体* 以及 `code` 与 ~~删除~~ 还有 [文档](https://example.com/a?b=1) \\*字面星号\\*"
        )
        #expect(spans.contains { $0.text == "加粗" && $0.bold })
        #expect(spans.contains { $0.text == "斜体" && $0.italic })
        #expect(spans.contains { $0.text == "code" && $0.inlineCode })
        #expect(spans.contains { $0.text == "删除" && $0.strikethrough })
        #expect(spans.contains { $0.text == "文档" && $0.linkURL == "https://example.com/a?b=1" })
        #expect(spans.contains { $0.text.contains("*字面星号*") && !$0.italic })
    }

    @Test func highlightsLeadInAndHeadingTimestamp() {
        let leadIn = MarkdownDocumentParser.parseInlineWithLeadInHighlight("业务背景：示例公司推进架构升级。")
        #expect(leadIn.first?.text == "业务背景：" && leadIn.first?.bold == true)
        #expect(leadIn.last?.text == "示例公司推进架构升级。" && leadIn.last?.bold == false)

        let heading = MarkdownDocumentParser.parseHeadingInline("1. 项目背景介绍 `[00:00 - 02:12]`")
        #expect(heading.first?.text.trimmingCharacters(in: .whitespaces) == "1. 项目背景介绍")
        #expect(heading.last?.text == "[00:00 - 02:12]" && heading.last?.inlineCode == true && heading.last?.emphasis == .muted)
    }

    @Test func splitsInlineNumberedSummaryItems() {
        let inline = "1）第一条结论。2）第二条结论。3）第三条结论。"
        #expect(MarkdownDocumentParser.splitSummaryItems(inline) == ["第一条结论。", "第二条结论。", "第三条结论。"])

        let multiline = "- 条目 A\n条目 B"
        #expect(MarkdownDocumentParser.splitSummaryItems(multiline) == ["- 条目 A", "条目 B"])

        let dotted = "1. 第一条（增长3.5倍）。2. 第二条。3. 第三条。"
        #expect(MarkdownDocumentParser.splitSummaryItems(dotted) == ["第一条（增长3.5倍）。", "第二条。", "第三条。"])
    }

    @Test func parsesBlocksIncludingNestedListsTablesQuotesCodeAndDividers() {
        let md = """
        ### 1. 讨论主题 `[00:00 - 01:00]`
        - 一级要点：包含 **加粗**
          - 二级子项
        1. 第一步
        2. 第二步
        > 引用说明
        ```swift
        let x = 1
        ```
        ---
        | 列A | 列B |
        | --- | --- |
        | 值1 | 值2 |
        - [x] 已完成任务
        - [ ] 未完成任务
        """
        let nodes = MarkdownDocumentParser.parseMarkdownBlocks(md)
        #expect(nodes.contains { if case .heading(3, _) = $0 { return true }; return false })
        #expect(nodes.contains {
            if case let .bulletItem(_, children) = $0, !children.isEmpty { return true }
            return false
        })
        #expect(nodes.contains { if case .orderedItem = $0 { return true }; return false })
        #expect(nodes.contains { if case .quote = $0 { return true }; return false })
        #expect(nodes.contains { if case let .codeBlock(lang, code) = $0 { return lang == "swift" && code == "let x = 1" }; return false })
        #expect(nodes.contains { if case .divider = $0 { return true }; return false })
        #expect(nodes.contains { if case let .table(headers, rows) = $0 { return headers.count == 2 && rows.count == 1 }; return false })
        #expect(nodes.contains { if case let .todoItem(done, _) = $0 { return done }; return false })
        #expect(nodes.contains { if case let .todoItem(done, _) = $0 { return !done }; return false })
    }

    @Test func summaryBuilderExcludesCorrectionNotesAndTranscripts() {
        let artifact = MeetingArtifact(
            recordingID: "rec-builder-1",
            title: "季度架构评审",
            sourceTitle: "示例录音 1",
            category: .meeting,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 300,
            summary: "1）项目背景明确。2）一期做薄。",
            actionItems: [ActionItem(description: "输出方案", owner: "张三", due: "周五")],
            decisions: ["边界确认：一期不做强计划系统"],
            keyTopics: ["架构", "发布"],
            speakerProfiles: [
                SpeakerProfile(id: "S1", inferredName: "主讲人", roleDescription: "主导项目背景讲解"),
                SpeakerProfile(id: "S2", inferredName: "主讲人", roleDescription: "同一主讲人，声纹漂移归并"),
            ],
            summaryDiscussionMarkdown: "### 1. 背景 `[00:00 - 05:00]`\n- 关键内容：**本地部署**",
            correctionNotes: "敏感纠错词->不应进入总结文档",
            cleanedTranscript: [SpeakerSegment(start: 0, end: 10, speaker: "主讲人", text: "不应出现的实录")],
            rawTranscript: [SpeakerSegment(start: 0, end: 10, speaker: "S1", text: "不应出现的原始稿")]
        )

        let doc = MeetingSummaryDocumentBuilder.build(artifact: artifact, timeZone: TimeZone(secondsFromGMT: 0)!)
        let rendered = FeishuDocxRenderer().render(doc)

        let jsonEncoder = JSONEncoder()
        func encodeNodes(_ nodes: [FeishuDocxNode]) -> String {
            var chunks: [String] = []
            for node in nodes {
                switch node {
                case let .leaf(block):
                    if let d = try? jsonEncoder.encode(block), let s = String(data: d, encoding: .utf8) {
                        chunks.append(s)
                    }
                case let .container(block, children):
                    if let d = try? jsonEncoder.encode(block), let s = String(data: d, encoding: .utf8) {
                        chunks.append(s)
                    }
                    chunks.append(encodeNodes(children))
                case let .table(headers, rows):
                    if let d = try? jsonEncoder.encode(headers), let s = String(data: d, encoding: .utf8) {
                        chunks.append(s)
                    }
                    if let d = try? jsonEncoder.encode(rows), let s = String(data: d, encoding: .utf8) {
                        chunks.append(s)
                    }
                }
            }
            return chunks.joined(separator: "\n")
        }

        let payload = encodeNodes(rendered)
        #expect(!payload.contains("敏感纠错词"))
        #expect(!payload.contains("不应出现的实录"))
        #expect(!payload.contains("不应出现的原始稿"))
        #expect(!payload.contains("**本地部署**"))
        #expect(!payload.contains("声纹漂移归并"))
        #expect(payload.contains("主导项目背景讲解"))
        #expect(payload.contains("S1\\/S2") || payload.contains("S1/S2"))
        #expect(payload.contains("\"bold\":true"))
        #expect(payload.contains("\"inline_code\":true"))
        #expect(payload.contains("\"text_color\":5"))
        #expect(payload.contains("\"text_color\":2"))
        #expect(payload.contains("\"block_type\":22"))
    }

    @Test func summaryBuilderFollowsCanonicalLocalArchiveOrderAndKeepsIDsOnlyInRoleList() {
        let artifact = MeetingArtifact(
            recordingID: "rec-order-1",
            title: "顺序一致性验证",
            sourceTitle: "录音 4",
            category: .meeting,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 600,
            summary: "1）核心结论一。2）核心结论二。",
            actionItems: [ActionItem(description: "完成评审", owner: "老林", due: "周五")],
            decisions: ["采用统一方案"],
            keyTopics: ["统一模板"],
            speakerProfiles: [
                SpeakerProfile(id: "S0", inferredName: "产品经理", roleDescription: "负责会议主持"),
                SpeakerProfile(id: "S1", inferredName: "老林", roleDescription: "项目负责人"),
                SpeakerProfile(id: "S2", inferredName: "老林", roleDescription: "同一人"),
            ],
            summaryDiscussionMarkdown: "### 1. 议题一 `[00:00 - 10:00]`\n- 老林提出边界。",
            cleanedTranscript: [SpeakerSegment(start: 0, end: 10, speaker: "老林（S1/S2）", text: "实录内容")],
            rawTranscript: []
        )

        let doc = MeetingSummaryDocumentBuilder.build(artifact: artifact, timeZone: TimeZone(secondsFromGMT: 0)!)
        let headings = doc.nodes.compactMap { node -> String? in
            guard case let .heading(_, spans) = node else { return nil }
            return spans.map(\.text).joined()
        }

        let idxBasic = headings.firstIndex(of: "一、基本信息")
        let idxRoles = headings.firstIndex(of: "参会角色说明")
        let idxCore = headings.firstIndex(of: "二、核心结论与待办摘要")
        let idxSummary = headings.firstIndex(of: "核心摘要")
        let idxTodo = headings.firstIndex(of: "待办事项")
        let idxDecisions = headings.firstIndex(of: "关键决策")
        let idxDiscussion = headings.firstIndex(of: "三、主题讨论精要")

        #expect(idxBasic != nil && idxRoles != nil && idxCore != nil && idxSummary != nil && idxTodo != nil && idxDecisions != nil && idxDiscussion != nil)
        #expect(idxBasic! < idxRoles!)
        #expect(idxRoles! < idxCore!)
        #expect(idxCore! < idxSummary!)
        #expect(idxSummary! < idxTodo!)
        #expect(idxTodo! < idxDecisions!)
        #expect(idxDecisions! < idxDiscussion!)

        let roleBulletTexts = doc.nodes.compactMap { node -> String? in
            guard case let .bulletItem(spans, _) = node else { return nil }
            return spans.map(\.text).joined()
        }
        #expect(roleBulletTexts.contains { $0.contains("老林") && $0.contains("S1/S2") })
        #expect(roleBulletTexts.contains { $0.contains("产品经理") && $0.contains("S0") })
    }

    @Test func speakerSanitizerCleansParentheticalAndBareIDsWithoutCorruptingTechnicalTerms() {
        let knownIDs: Set<String> = ["S0", "S1", "S2", "S3", "S5"]
        let idToName: [String: String] = [
            "S0": "产品经理",
            "S1": "老林",
            "S2": "老林",
            "S3": "研发代表A",
            "S5": "测试代表B",
        ]

        // Parenthetical IDs in owners & body text
        #expect(
            SummarySpeakerSanitizer.sanitizeOwner("产品经理/会议主持（S0）", idToName: idToName, knownCompactIDs: knownIDs)
                == "产品经理/会议主持"
        )
        #expect(
            SummarySpeakerSanitizer.sanitizeOwner("后端开发（S1）与前端开发（S3等）", idToName: idToName, knownCompactIDs: knownIDs)
                == "后端开发与前端开发"
        )
        #expect(
            SummarySpeakerSanitizer.sanitizeBodyText("王经理（原 S0/S1）确认 (S2) 推进。", idToName: idToName, knownCompactIDs: knownIDs)
                == "王经理确认推进。"
        )

        // Bare IDs replaced & merged duplicates collapsed
        #expect(
            SummarySpeakerSanitizer.sanitizeBodyText("S3/S5认为缺少SOP；S1/S2同意按S0方案执行。", idToName: idToName, knownCompactIDs: knownIDs)
                == "研发代表A/测试代表B认为缺少SOP；老林同意按产品经理方案执行。"
        )

        // Technical terms preserved
        #expect(
            SummarySpeakerSanitizer.sanitizeBodyText("迁移到 AWS S3 和 S3 存储桶，PS3 与 V6.5 不受影响。", idToName: idToName, knownCompactIDs: knownIDs)
                == "迁移到 AWS S3 和 S3 存储桶，PS3 与 V6.5 不受影响。"
        )

        // Canonical name map strips （疑似） and parenthetical IDs
        let profiles = [
            SpeakerProfile(id: "S0", inferredName: "产品经理（疑似）", roleDescription: ""),
            SpeakerProfile(id: "S1", inferredName: "老林（S1）", roleDescription: ""),
        ]
        let map = SummarySpeakerSanitizer.canonicalNameMap(from: profiles, knownCompactIDs: knownIDs)
        #expect(map["S0"] == "产品经理")
        #expect(map["S1"] == "老林")

        // Meta-inference parentheticals removed, normal business parentheticals preserved
        let dirtyRole = "核心项目负责人（S3在第68段直接称呼“老林”，对照参考词表确认）（负责合同相关模块）。把控迁移边界（每日凌晨2点刷新）。"
        let cleanRole = SummarySpeakerSanitizer.sanitizeRoleDescription(dirtyRole)
        #expect(!cleanRole.contains("第68段"))
        #expect(!cleanRole.contains("参考词表"))
        #expect(cleanRole.contains("核心项目负责人"))
        #expect(cleanRole.contains("（负责合同相关模块）"))
        #expect(cleanRole.contains("（每日凌晨2点刷新）"))
    }

    @Test func splitElementsPreservesStyleAcrossChunks() {
        let styled = FeishuDocxBlock.TextElement(
            textRun: .init(
                content: String(repeating: "a", count: 12),
                textElementStyle: .init(bold: true, textColor: 5)
            )
        )
        let chunks = FeishuDocxRenderer().splitElements([styled], maxCharacters: 5)
        #expect(chunks.count == 3)
        #expect(chunks[0][0].textRun.content.count == 5)
        #expect(chunks[1][0].textRun.content.count == 5)
        #expect(chunks[2][0].textRun.content.count == 2)
        #expect(chunks.allSatisfy { $0[0].textRun.textElementStyle?.bold == true && $0[0].textRun.textElementStyle?.textColor == 5 })
    }
}
