import Foundation
import Testing
@testable import ClerkCore

@Suite("Integrations: LocalDirectoryArchive")
struct IntegrationsLocalDirectoryArchiveTests {
    @Test("Exports flat standard Markdown without frontmatter or dialogue link")
    func exportsFlatStandardMarkdown() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-local-dir-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let utc = TimeZone(secondsFromGMT: 0)!
        let archive = LocalDirectoryArchive(targetDirectory: tempRoot, timeZone: utc)
        let recordedAt = Date(timeIntervalSince1970: 1_765_880_000) // 2025-12-16

        let artifact = MeetingArtifact(
            recordingID: "rec-export-1",
            title: "产品周会",
            sourceTitle: "2025-12-16 录音",
            category: .meeting,
            recordedAt: recordedAt,
            duration: 185,
            summary: "1. 确定 v1.0.6 范围。",
            actionItems: [ActionItem(description: "完成本地目录导出", owner: "张三", due: "周五")],
            decisions: ["保持标准 Markdown 语法"],
            summaryDiscussionMarkdown: nil,
            cleanedTranscript: [SpeakerSegment(start: 0, end: 10, speaker: "S0", text: "今天确认 v1.0.6。")],
            rawTranscript: [SpeakerSegment(start: 0, end: 10, speaker: "S0", text: "今天确认 v1.0.6。")],
            hasAISummary: true
        )

        let record = try await archive.archive(artifact: artifact)
        let expectedURL = tempRoot.appendingPathComponent("产品周会(2025-12-16).md")
        #expect(record.targetID == LocalDirectoryArchive.channelID)
        #expect(record.location == expectedURL.path)
        #expect(record.externalID == "产品周会(2025-12-16).md")

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempRoot.path)
        #expect(entries == ["产品周会(2025-12-16).md"])

        let content = try String(contentsOf: expectedURL, encoding: .utf8)
        #expect(content.hasPrefix("# 产品周会\n"))
        #expect(!content.hasPrefix("---\n"))
        #expect(!content.contains("_对话实录.md"))
        #expect(!content.contains("详见同目录对话实录文档"))
        #expect(content.contains("确定 v1.0.6 范围"))
        #expect(content.contains("完成本地目录导出"))
    }

    @Test("Appends _2 and _3 suffixes without overwriting existing files")
    func appendsNumericSuffixOnCollision() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-local-dir-collision-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let utc = TimeZone(secondsFromGMT: 0)!
        let archive = LocalDirectoryArchive(targetDirectory: tempRoot, timeZone: utc)
        let recordedAt = Date(timeIntervalSince1970: 1_765_880_000)

        let artifact = MeetingArtifact(
            recordingID: "rec-export-col",
            title: "撞名会议",
            category: .meeting,
            recordedAt: recordedAt,
            duration: 60,
            summary: "核心结论",
            cleanedTranscript: [],
            rawTranscript: [],
            hasAISummary: true
        )

        let first = try await archive.archive(artifact: artifact)
        let customAnnotation = "\n\n用户手写批注：不要覆盖我\n"
        let firstURL = URL(fileURLWithPath: first.location)
        try (String(contentsOf: firstURL, encoding: .utf8) + customAnnotation)
            .write(to: firstURL, atomically: true, encoding: .utf8)

        let second = try await archive.archive(artifact: artifact)
        let third = try await archive.archive(artifact: artifact)

        #expect(first.externalID == "撞名会议(2025-12-16).md")
        #expect(second.externalID == "撞名会议(2025-12-16)_2.md")
        #expect(third.externalID == "撞名会议(2025-12-16)_3.md")
        #expect(try String(contentsOf: firstURL, encoding: .utf8).contains("用户手写批注：不要覆盖我"))
    }

    @Test("Rejects internal archive root and its subdirectories")
    func rejectsArchiveRootOrSubdirectory() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-local-dir-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archiveRoot = tempRoot.appendingPathComponent("ClerkArchive", isDirectory: true)
        let subDir = archiveRoot.appendingPathComponent("2026-12", isDirectory: true)
        let externalDir = tempRoot.appendingPathComponent("ObsidianVault", isDirectory: true)

        #expect(LocalDirectoryArchive.validateTargetPath("", againstArchiveRoot: archiveRoot.path) != nil)
        #expect(LocalDirectoryArchive.validateTargetPath(archiveRoot.path, againstArchiveRoot: archiveRoot.path) != nil)
        #expect(LocalDirectoryArchive.validateTargetPath(subDir.path, againstArchiveRoot: archiveRoot.path) != nil)
        #expect(LocalDirectoryArchive.validateTargetPath(externalDir.path, againstArchiveRoot: archiveRoot.path) == nil)

        let badArchive = LocalDirectoryArchive(targetDirectory: subDir, excludedArchiveRoot: archiveRoot)
        let artifact = MeetingArtifact(
            recordingID: "rec-guard",
            title: "测试",
            category: .meeting,
            recordedAt: Date(),
            duration: 10,
            summary: "摘要",
            cleanedTranscript: [],
            rawTranscript: [],
            hasAISummary: true
        )

        var threw = false
        do {
            _ = try await badArchive.archive(artifact: artifact)
        } catch {
            threw = true
        }
        #expect(threw)
    }

    @Test("Rejects export when artifact has no AI summary")
    func rejectsWhenNoAISummary() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-local-dir-nosum-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archive = LocalDirectoryArchive(targetDirectory: tempRoot)
        let artifact = MeetingArtifact(
            recordingID: "rec-nosum",
            title: "纯本地录音",
            category: .personalNote,
            recordedAt: Date(),
            duration: 20,
            summary: "仅本地转写",
            cleanedTranscript: [],
            rawTranscript: [],
            hasAISummary: false
        )

        var threw = false
        do {
            _ = try await archive.archive(artifact: artifact)
        } catch {
            threw = true
        }
        #expect(threw)
    }
}
