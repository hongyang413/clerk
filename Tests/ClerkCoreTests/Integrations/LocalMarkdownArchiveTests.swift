import Foundation
import Testing
@testable import ClerkCore

@Suite("Integrations: LocalMarkdownArchive")
struct IntegrationsLocalMarkdownArchiveTests {
    @Test func writesSummaryAndFlatDialogueInPerRecordingWorkspaceDirectory() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-md-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let utc = TimeZone(secondsFromGMT: 0)!
        let archive = LocalMarkdownArchive(baseDirectory: tempRoot, timeZone: utc)

        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 16
        components.hour = 9
        components.minute = 30
        components.second = 0
        components.timeZone = utc
        let recordedAt = Calendar(identifier: .gregorian).date(from: components)!

        let artifact = MeetingArtifact(
            recordingID: "rec-md-1",
            title: "项目/复盘: Q4*计划?",
            sourceTitle: "项目/复盘: Q4*计划?",
            category: .meeting,
            recordedAt: recordedAt,
            duration: 125,
            summary: "对齐了 Q4 交付目标。",
            actionItems: [
                ActionItem(description: "输出技术方案", owner: "李四", due: "明天"),
            ],
            decisions: ["采用方案 A"],
            keyTopics: ["Q4", "架构"],
            speakerProfiles: [
                SpeakerProfile(id: "S0", inferredName: "王经理", roleDescription: "主讲人"),
                SpeakerProfile(id: "S1", inferredName: "王经理", roleDescription: "与 S0 声纹误拆"),
                SpeakerProfile(id: "S2", inferredName: "李四", roleDescription: "研发负责人"),
            ],
            summaryDiscussionMarkdown: "### 1. Q4 交付目标 `[00:00 - 02:05]`\n- 采用方案 A，李四明天输出技术方案。",
            correctionNotes: "归并 S0/S1 为王经理。",
            cleanedTranscript: [
                SpeakerSegment(start: 0, end: 45, speaker: "王经理（S0/S1）", text: "我们开始对齐 Q4 交付目标。"),
                SpeakerSegment(start: 46, end: 125, speaker: "李四（S2）", text: "好的，我明天输出技术方案。"),
            ],
            rawTranscript: []
        )

        let record = try await archive.archive(artifact: artifact)

        let expectedWorkspace = tempRoot
            .appendingPathComponent("2026-12", isDirectory: true)
            .appendingPathComponent("项目-复盘- Q4-计划-(2026-12-16)", isDirectory: true)
        let expectedSummaryPath = expectedWorkspace
            .appendingPathComponent("项目-复盘- Q4-计划-(2026-12-16).md")
            .path
        let expectedDialoguePath = expectedWorkspace
            .appendingPathComponent("项目-复盘- Q4-计划-(2026-12-16)_对话实录.md")
            .path

        #expect(record.targetID == "local_markdown")
        #expect(record.location == expectedSummaryPath)
        #expect(record.externalID == expectedDialoguePath)
        #expect(FileManager.default.fileExists(atPath: expectedSummaryPath))
        #expect(FileManager.default.fileExists(atPath: expectedDialoguePath))

        let summaryContent = try String(contentsOfFile: expectedSummaryPath, encoding: .utf8)
        #expect(summaryContent.contains("# 项目/复盘: Q4*计划?"))
        #expect(summaryContent.contains("完整精校对话实录"))
        #expect(summaryContent.contains("## 一、基本信息"))
        #expect(!summaryContent.contains("整理与纠错说明"))
        #expect(!summaryContent.contains("归并 S0/S1 为王经理。"))
        #expect(summaryContent.contains("王经理（原 `S0/S1`）"))
        #expect(!summaryContent.contains("与 S0 声纹误拆"))
        #expect(summaryContent.contains("## 二、核心结论与待办摘要"))
        #expect(summaryContent.contains("- [ ] 输出技术方案（@李四，截止: 明天）"))
        #expect(summaryContent.contains("## 三、主题讨论精要"))
        #expect(summaryContent.contains("### 1. Q4 交付目标 `[00:00 - 02:05]`"))
        #expect(!summaryContent.contains("我们开始对齐 Q4 交付目标。"))

        let dialogueContent = try String(contentsOfFile: expectedDialoguePath, encoding: .utf8)
        #expect(dialogueContent.contains("（对话实录）"))
        #expect(dialogueContent.contains("声纹归并与纠错说明"))
        #expect(dialogueContent.contains("归并 S0/S1 为王经理。"))
        #expect(dialogueContent.contains("## 对话实录"))
        #expect(dialogueContent.contains("**王经理（S0/S1）** `[00:00 - 00:45]`\n\n我们开始对齐 Q4 交付目标。"))
        #expect(dialogueContent.contains("**李四（S2）** `[00:46 - 02:05]`\n\n好的，我明天输出技术方案。"))
        #expect(!dialogueContent.contains("### 1. Q4 交付目标"))

        // Helper checks
        #expect(LocalMarkdownArchive.dialogueFileURL(forSummaryPath: expectedSummaryPath).path == expectedDialoguePath)
        #expect(LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: expectedSummaryPath)?.path == expectedWorkspace.path)
        #expect(LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: "/tmp/2026-12/flat.md") == nil)
    }

    @Test func truncatesLongSummaryTitleWhilePreservingDateSuffixAndFallsBackWhenEmpty() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1_765_880_000) // 2025-12-16
        let longTitle = String(repeating: "超长标题", count: 30)
        let archiveTitle = RecordingTitleHelper.preferredArchiveTitle(
            summaryTitle: longTitle,
            sourceTitle: "示例录音 1",
            recordedAt: date,
            timeZone: utc
        )
        #expect(archiveTitle.hasSuffix("(2025-12-16)"))
        #expect(archiveTitle.count == 68 + "(2025-12-16)".count)

        let fallback = RecordingTitleHelper.preferredArchiveTitle(
            summaryTitle: "   ",
            sourceTitle: "原始备忘",
            recordedAt: date,
            timeZone: utc
        )
        #expect(fallback == "原始备忘(2025-12-16)")
    }

    @Test func splitsLongDialogueTurnsAndFormatsMultiLineSummaryAndNotes() {
        let shortText = "这是一段不超过三百字的发言，应当保持单段不拆。"
        #expect(LocalMarkdownArchive.splitIntoReadableParagraphs(shortText) == [shortText])

        let p1 = String(repeating: "我们先讨论架构主干与领域边界，确保方案清晰可落地。", count: 6) // ~144 chars
        let p2 = "第二个问题是快照与实体并存的实现策略，我们需要明确底层数据模型。" + String(repeating: "这一部分需要给出清晰的职责划分与接口契约。", count: 6)
        let tail = "最后补充一句简短结语。" // < 60 chars, should merge into previous paragraph
        let paragraphs = LocalMarkdownArchive.splitIntoReadableParagraphs(p1 + p2 + tail)
        #expect(paragraphs.count == 2)
        #expect(paragraphs[0] == p1)
        #expect(paragraphs[1].hasPrefix("第二个问题"))
        #expect(paragraphs[1].hasSuffix(tail))

        let commaFallback = String(repeating: "这是一个没有句号的超长口语连续表达片段，", count: 25)
        let commaParts = LocalMarkdownArchive.splitIntoReadableParagraphs(commaFallback)
        #expect(commaParts.count >= 2)
        #expect(commaParts.allSatisfy { $0.count <= 360 })

        let archive = LocalMarkdownArchive(baseDirectory: FileManager.default.temporaryDirectory, timeZone: TimeZone(secondsFromGMT: 0)!)
        let artifact = MeetingArtifact(
            recordingID: "rec-fmt-1",
            title: "格式测试",
            category: .meeting,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 60,
            summary: "1. 第一条核心结论。2. 第二条核心结论（增长3.5倍）。3. 第三条核心结论。",
            correctionNotes: "声纹归并：合并 S0/S1。\n术语全局纠偏：星云网管->星云网关(2次)。",
            cleanedTranscript: [],
            rawTranscript: []
        )
        let summaryMD = archive.renderMarkdown(artifact: artifact)
        #expect(summaryMD.contains("1. 第一条核心结论。\n2. 第二条核心结论（增长3.5倍）。\n3. 第三条核心结论。"))

        let dialogueMD = archive.renderDialogueMarkdown(artifact: artifact)
        #expect(dialogueMD.contains("- **声纹归并与纠错说明**：\n  - 声纹归并：合并 S0/S1。\n  - 术语全局纠偏：星云网管->星云网关(2次)。"))
    }

    @Test func archivesDialogueOnlyAndRemovesStaleSummaryWhenHasAISummaryIsFalse() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-md-local-only-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let utc = TimeZone(secondsFromGMT: 0)!
        let archive = LocalMarkdownArchive(baseDirectory: tempRoot, timeZone: utc)
        let recordedAt = Date(timeIntervalSince1970: 1_765_880_000) // 2025-12-16

        let workspace = LocalMarkdownArchive.workspaceDirectoryURL(
            baseDirectory: tempRoot,
            archiveTitle: "本地录音(2025-12-16)",
            recordedAt: recordedAt,
            timeZone: utc
        )
        let staleSummaryURL = LocalMarkdownArchive.summaryFileURL(in: workspace, archiveTitle: "本地录音(2025-12-16)")
        let expectedDialogueURL = LocalMarkdownArchive.dialogueFileURL(in: workspace, archiveTitle: "本地录音(2025-12-16)")

        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("stale summary".utf8).write(to: staleSummaryURL)

        let artifact = MeetingArtifact(
            recordingID: "rec-local-1",
            title: "本地录音",
            sourceTitle: "本地录音",
            category: .personalNote,
            recordedAt: recordedAt,
            duration: 30,
            summary: "仅本地转写模式（未调用远端 AI）。内容节选：你好",
            cleanedTranscript: [SpeakerSegment(start: 0, end: 5, speaker: "S0", text: "你好")],
            rawTranscript: [SpeakerSegment(start: 0, end: 5, speaker: "S0", text: "你好")],
            hasAISummary: false
        )

        let record = try await archive.archive(artifact: artifact)
        #expect(record.location == expectedDialogueURL.path)
        #expect(record.externalID == expectedDialogueURL.path)
        #expect(LocalMarkdownArchive.isDialogueFilePath(record.location) == true)
        #expect(LocalMarkdownArchive.dialogueFileURL(forSummaryPath: record.location).path == expectedDialogueURL.path)
        #expect(LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: record.location)?.path == workspace.path)
        #expect(FileManager.default.fileExists(atPath: expectedDialogueURL.path))
        #expect(!FileManager.default.fileExists(atPath: staleSummaryURL.path))
    }

    @Test func encodesParenthesesAndSpacesInDialogueRelativeLink() {
        let archive = LocalMarkdownArchive(baseDirectory: FileManager.default.temporaryDirectory, timeZone: TimeZone(secondsFromGMT: 0)!)
        let artifact = MeetingArtifact(
            recordingID: "rec-paren-1",
            title: "录音 3",
            category: .personalNote,
            recordedAt: Date(timeIntervalSince1970: 1_765_880_000),
            duration: 12,
            summary: "测试括号编码",
            cleanedTranscript: [],
            rawTranscript: []
        )
        let md = archive.renderMarkdown(artifact: artifact, dialogueFilename: "录音 3(2026-12-23)_对话实录.md")
        #expect(md.contains("[录音 3(2026-12-23)_对话实录.md](./%E5%BD%95%E9%9F%B3%203%282026-12-23%29_%E5%AF%B9%E8%AF%9D%E5%AE%9E%E5%BD%95.md)"))
        #expect(!md.contains("(./%E5%BD%95%E9%9F%B3%203(2026-12-23)"))
    }
}
