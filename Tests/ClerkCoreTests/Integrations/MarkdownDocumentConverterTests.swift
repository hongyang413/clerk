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
