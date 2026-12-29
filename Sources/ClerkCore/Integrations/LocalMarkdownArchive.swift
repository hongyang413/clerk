import Foundation

public final class LocalMarkdownArchive: ArchiveTarget, Sendable {
    public let id = "local_markdown"
    public let displayName = "本地 Markdown 归档"

    public let baseDirectory: URL
    private let timeZone: TimeZone

    public init(baseDirectory: URL, timeZone: TimeZone = .current) {
        self.baseDirectory = baseDirectory
        self.timeZone = timeZone
    }

    public convenience init(baseDirectoryPath: String, timeZone: TimeZone = .current) {
        let expanded = (baseDirectoryPath as NSString).expandingTildeInPath
        self.init(baseDirectory: URL(fileURLWithPath: expanded, isDirectory: true), timeZone: timeZone)
    }

    // MARK: - Workspace & Dual-Document Path Helpers

    public static func isMonthFolderName(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}$"#, options: .regularExpression) != nil
    }

    public static func workspaceDirectoryURL(
        baseDirectory: URL,
        archiveTitle: String,
        recordedAt: Date,
        timeZone: TimeZone = .current
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM"
        let monthFolder = formatter.string(from: recordedAt)
        return baseDirectory
            .appendingPathComponent(monthFolder, isDirectory: true)
            .appendingPathComponent(archiveTitle, isDirectory: true)
    }

    public static func summaryFileURL(in workspaceDirectory: URL, archiveTitle: String) -> URL {
        workspaceDirectory.appendingPathComponent("\(archiveTitle).md", isDirectory: false)
    }

    public static func dialogueFileURL(in workspaceDirectory: URL, archiveTitle: String) -> URL {
        workspaceDirectory.appendingPathComponent("\(archiveTitle)_对话实录.md", isDirectory: false)
    }

    public static func isDialogueFilePath(_ path: String) -> Bool {
        let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        return base.hasSuffix("_对话实录")
    }

    public static func dialogueFileURL(forSummaryPath summaryPath: String) -> URL {
        if isDialogueFilePath(summaryPath) {
            return URL(fileURLWithPath: summaryPath)
        }
        let summaryURL = URL(fileURLWithPath: summaryPath)
        let dir = summaryURL.deletingLastPathComponent()
        let base = summaryURL.deletingPathExtension().lastPathComponent
        return dir.appendingPathComponent("\(base)_对话实录.md", isDirectory: false)
    }

    /// Returns the per-recording workspace directory when `summaryPath` resides inside `yyyy-MM/<workspace>/`.
    /// Returns `nil` for legacy flat files sitting directly under `yyyy-MM/`.
    public static func workspaceDirectoryURL(forSummaryPath summaryPath: String) -> URL? {
        let summaryURL = URL(fileURLWithPath: summaryPath)
        let parent = summaryURL.deletingLastPathComponent()
        let parentName = parent.lastPathComponent
        if isMonthFolderName(parentName) {
            return nil
        }
        let grandParentName = parent.deletingLastPathComponent().lastPathComponent
        if isMonthFolderName(grandParentName) {
            return parent
        }
        return nil
    }

    public static func encodeMarkdownRelativePath(_ filename: String) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()<>\"' "))
        return filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? filename
    }

    public func validateConfig() async throws {
        let path = baseDirectory.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            throw IntegrationError.invalidConfiguration("Local archive directory is empty")
        }
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func archive(artifact: MeetingArtifact) async throws -> ArchiveRecord {
        try await validateConfig()

        let sanitizedTitle = RecordingTitleHelper.preferredArchiveTitle(
            summaryTitle: artifact.title,
            sourceTitle: artifact.sourceTitle,
            recordedAt: artifact.recordedAt,
            timeZone: timeZone
        )

        let workspaceDir = Self.workspaceDirectoryURL(
            baseDirectory: baseDirectory,
            archiveTitle: sanitizedTitle,
            recordedAt: artifact.recordedAt,
            timeZone: timeZone
        )
        try FileManager.default.createDirectory(at: workspaceDir, withIntermediateDirectories: true)

        let summaryURL = Self.summaryFileURL(in: workspaceDir, archiveTitle: sanitizedTitle)
        let dialogueURL = Self.dialogueFileURL(in: workspaceDir, archiveTitle: sanitizedTitle)

        let dialogueFilename = dialogueURL.lastPathComponent
        let dialogueMarkdown = renderDialogueMarkdown(artifact: artifact)
        guard let dialogueData = dialogueMarkdown.data(using: .utf8) else {
            throw IntegrationError.invalidConfiguration("Failed to encode Markdown as UTF-8")
        }
        try dialogueData.write(to: dialogueURL, options: .atomic)

        if artifact.hasAISummary {
            let summaryMarkdown = renderMarkdown(artifact: artifact, dialogueFilename: dialogueFilename)
            guard let summaryData = summaryMarkdown.data(using: .utf8) else {
                throw IntegrationError.invalidConfiguration("Failed to encode Markdown as UTF-8")
            }
            try summaryData.write(to: summaryURL, options: .atomic)

            return ArchiveRecord(
                targetID: id,
                title: artifact.title,
                location: summaryURL.path,
                externalID: dialogueURL.path
            )
        }

        if FileManager.default.fileExists(atPath: summaryURL.path) {
            try? FileManager.default.removeItem(at: summaryURL)
        }

        return ArchiveRecord(
            targetID: id,
            title: artifact.title,
            location: dialogueURL.path,
            externalID: dialogueURL.path
        )
    }

    // MARK: - Document 1: Proofread Dialogue Transcript (Flat Timeline)

    public func renderDialogueMarkdown(artifact: MeetingArtifact) -> String {
        let recordedAtText = formatDate(artifact.recordedAt, format: "yyyy-MM-dd HH:mm")
        let durationText = Self.formatDuration(artifact.duration)
        let categoryLabel = Self.categoryDisplayName(artifact.category)

        var lines: [String] = [
            "# \(artifact.title)（对话实录）",
            "",
            "> 本文件为精校对话实录（谁在什么时间说了什么事，不做摘要总结）。",
            "",
            "## 基本信息",
            "",
        ]
        if let sourceTitle = artifact.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            lines.append("- **原始录音**：`\(sourceTitle)`")
        }
        lines.append("- **录制时间**：\(recordedAtText)")
        lines.append("- **音频时长**：\(durationText)")
        lines.append("- **分类**：\(categoryLabel)")

        if let notes = artifact.correctionNotes?.trimmingCharacters(in: .whitespacesAndNewlines),
           !notes.isEmpty {
            let noteLines = notes
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if noteLines.count == 1 {
                lines.append("- **声纹归并与纠错说明**：\(noteLines[0])")
            } else if noteLines.count > 1 {
                lines.append("- **声纹归并与纠错说明**：")
                for noteLine in noteLines {
                    lines.append("  - \(noteLine)")
                }
            }
        }
        appendGroupedSpeakerProfiles(artifact.speakerProfiles, to: &lines)

        lines.append("")
        lines.append("---")
        lines.append("")
        lines.append("## 对话实录")
        lines.append("")

        let segments = artifact.cleanedTranscript.isEmpty ? artifact.rawTranscript : artifact.cleanedTranscript
        appendFlatTranscript(segments, to: &lines)

        return lines.joined(separator: "\n")
    }

    // MARK: - Document 2: Meeting Summary

    public func renderMarkdown(
        artifact: MeetingArtifact,
        dialogueFilename: String? = nil,
        includeDialogueFallbackNote: Bool = true
    ) -> String {
        let recordedAtText = formatDate(artifact.recordedAt, format: "yyyy-MM-dd HH:mm")
        let durationText = Self.formatDuration(artifact.duration)
        let categoryLabel = Self.categoryDisplayName(artifact.category)

        let hasDiscussion = !(artifact.summaryDiscussionMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let useStructuredLayout = hasDiscussion || !artifact.organizedSections.isEmpty || !artifact.speakerProfiles.isEmpty

        if !useStructuredLayout {
            return renderStandardMarkdown(
                artifact: artifact,
                recordedAtText: recordedAtText,
                durationText: durationText,
                categoryLabel: categoryLabel,
                dialogueFilename: dialogueFilename
            )
        }

        var lines: [String] = [
            "# \(artifact.title)",
            "",
        ]
        if let dialogueFilename, !dialogueFilename.isEmpty {
            let encoded = Self.encodeMarkdownRelativePath(dialogueFilename)
            lines.append("> 完整精校对话实录：[\(dialogueFilename)](./\(encoded))")
            lines.append("")
        }

        lines.append("## 一、基本信息")
        lines.append("")
        if let sourceTitle = artifact.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            lines.append("- **原始录音**：`\(sourceTitle)`")
        }
        lines.append("- **录制时间**：\(recordedAtText)")
        lines.append("- **音频时长**：\(durationText)")
        lines.append("- **分类**：\(categoryLabel)")
        if !artifact.keyTopics.isEmpty {
            lines.append("- **关键词**：\(artifact.keyTopics.joined(separator: "、"))")
        }
        appendGroupedSpeakerProfiles(artifact.speakerProfiles, to: &lines)

        lines.append("")
        lines.append("---")
        lines.append("")
        lines.append("## 二、核心结论与待办摘要")
        lines.append("")
        lines.append("### 核心摘要")
        lines.append("")
        appendFormattedSummary(artifact.summary, to: &lines)

        lines.append("")
        lines.append("### 待办事项")
        lines.append("")
        appendActionItems(artifact.actionItems, to: &lines)

        lines.append("")
        lines.append("### 关键决策")
        lines.append("")
        appendDecisions(artifact.decisions, to: &lines)

        let discussionTrimmed = artifact.summaryDiscussionMarkdown?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSectionBody = !discussionTrimmed.isEmpty || !artifact.organizedSections.isEmpty

        if hasSectionBody || includeDialogueFallbackNote {
            lines.append("")
            lines.append("---")
            lines.append("")
            lines.append("## 三、主题讨论精要")
            lines.append("")

            if !discussionTrimmed.isEmpty {
                lines.append(discussionTrimmed)
                lines.append("")
            } else if !artifact.organizedSections.isEmpty {
                for (index, section) in artifact.organizedSections.enumerated() {
                    let timeSuffix = section.timeRange.flatMap { trimmed -> String? in
                        let t = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                        return t.isEmpty ? nil : " `[\(t)]`"
                    } ?? ""
                    lines.append("### \(index + 1). \(section.title)\(timeSuffix)")
                    lines.append("")
                    for turn in section.turns {
                        let turnTime = turn.timeRange.flatMap { trimmed -> String? in
                            let t = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                            return t.isEmpty ? nil : " `[\(t)]`"
                        } ?? ""
                        lines.append("**\(turn.speaker)**\(turnTime)：")
                        lines.append(turn.content)
                        lines.append("")
                    }
                    if index < artifact.organizedSections.count - 1 {
                        lines.append("---")
                        lines.append("")
                    }
                }
            } else {
                lines.append("（详见同目录对话实录文档）")
                lines.append("")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func renderStandardMarkdown(
        artifact: MeetingArtifact,
        recordedAtText: String,
        durationText: String,
        categoryLabel: String,
        dialogueFilename: String?
    ) -> String {
        var lines: [String] = [
            "# \(artifact.title)",
            "",
        ]
        if let dialogueFilename, !dialogueFilename.isEmpty {
            let encoded = Self.encodeMarkdownRelativePath(dialogueFilename)
            lines.append("> 完整精校对话实录：[\(dialogueFilename)](./\(encoded))")
            lines.append("")
        }
        if let sourceTitle = artifact.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            lines.append("- **原始录音**：`\(sourceTitle)`")
        }
        lines.append("- **录制时间**：\(recordedAtText)")
        lines.append("- **音频时长**：\(durationText)")
        lines.append("- **分类**：\(categoryLabel)")

        if !artifact.keyTopics.isEmpty {
            lines.append("- **关键词**：\(artifact.keyTopics.joined(separator: "、"))")
        }

        lines.append("")
        lines.append("## 核心摘要")
        lines.append("")
        appendFormattedSummary(artifact.summary, to: &lines)

        lines.append("")
        lines.append("## 待办事项")
        lines.append("")
        appendActionItems(artifact.actionItems, to: &lines)

        lines.append("")
        lines.append("## 关键决策")
        lines.append("")
        appendDecisions(artifact.decisions, to: &lines)

        lines.append("")
        lines.append("## 完整记录")
        lines.append("")
        let transcriptSegments = artifact.cleanedTranscript.isEmpty ? artifact.rawTranscript : artifact.cleanedTranscript
        appendFlatTranscript(transcriptSegments, to: &lines)

        return lines.joined(separator: "\n")
    }

    // MARK: - Formatting Helpers

    public struct GroupedSpeakerProfile: Sendable, Equatable {
        public let name: String
        public let ids: [String]
        public let role: String

        public init(name: String, ids: [String], role: String) {
            self.name = name
            self.ids = ids
            self.role = role
        }
    }

    static func groupedSpeakerProfiles(_ profiles: [SpeakerProfile]) -> [GroupedSpeakerProfile] {
        guard !profiles.isEmpty else { return [] }

        var order: [String] = []
        var idsByKey: [String: [String]] = [:]
        var nameByKey: [String: String] = [:]
        var rolesByKey: [String: [String]] = [:]

        for profile in profiles {
            let id = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = profile.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
            let role = profile.roleDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = (!name.isEmpty && name != id) ? "name:\(name)" : "id:\(id)"

            if idsByKey[key] == nil {
                order.append(key)
                idsByKey[key] = []
                nameByKey[key] = name
                rolesByKey[key] = []
            }
            if !id.isEmpty, !(idsByKey[key]?.contains(id) ?? false) {
                idsByKey[key]?.append(id)
            }
            if !role.isEmpty, !(rolesByKey[key]?.contains(role) ?? false) {
                rolesByKey[key]?.append(role)
            }
        }

        return order.map { key in
            let ids = (idsByKey[key] ?? []).sorted(by: TranscriptCompressor.compactSpeakerSort)
            let name = nameByKey[key] ?? ""
            let roles = rolesByKey[key] ?? []
            let selectedRole: String
            if roles.isEmpty {
                selectedRole = ""
            } else if roles.count == 1 {
                selectedRole = roles[0]
            } else {
                let substantive = roles.first { desc in
                    !desc.hasPrefix("同一主讲人")
                        && !desc.hasPrefix("与")
                }
                selectedRole = substantive ?? roles[0]
            }
            return GroupedSpeakerProfile(name: name, ids: ids, role: selectedRole)
        }
    }

    static func groupedSpeakerProfileLines(_ profiles: [SpeakerProfile]) -> [(label: String, role: String)] {
        groupedSpeakerProfiles(profiles).map { item in
            let label: String
            if !item.name.isEmpty && !item.ids.isEmpty && item.name != item.ids.joined(separator: "/") {
                label = "\(item.name)（原 `\(item.ids.joined(separator: "/"))`）"
            } else if !item.name.isEmpty {
                label = item.name
            } else {
                label = item.ids.joined(separator: "/")
            }
            return (label: label, role: item.role)
        }
    }

    private func appendGroupedSpeakerProfiles(_ profiles: [SpeakerProfile], to lines: inout [String]) {
        let grouped = Self.groupedSpeakerProfileLines(profiles)
        guard !grouped.isEmpty else { return }
        lines.append("- **角色标注**（结合上下文由原始编号归纳）：")
        for item in grouped {
            if item.role.isEmpty {
                lines.append("  - **\(item.label)**")
            } else {
                lines.append("  - **\(item.label)**：\(item.role)")
            }
        }
    }

    private func appendActionItems(_ items: [ActionItem], to lines: inout [String]) {
        if items.isEmpty {
            lines.append("（无）")
        } else {
            for item in items {
                var suffixParts: [String] = []
                if let owner = item.owner, !owner.isEmpty {
                    suffixParts.append("@\(owner)")
                }
                if let due = item.due, !due.isEmpty {
                    suffixParts.append("截止: \(due)")
                }
                let suffix = suffixParts.isEmpty ? "" : "（\(suffixParts.joined(separator: "，"))）"
                lines.append("- [ ] \(item.description)\(suffix)")
            }
        }
    }

    private func appendDecisions(_ decisions: [String], to lines: inout [String]) {
        if decisions.isEmpty {
            lines.append("（无）")
        } else {
            for decision in decisions {
                lines.append("- \(decision)")
            }
        }
    }

    private func appendFormattedSummary(_ summary: String, to lines: inout [String]) {
        let items = MarkdownDocumentParser.splitSummaryItems(summary)
        if items.isEmpty {
            lines.append("（无）")
        } else if items.count == 1 {
            lines.append(items[0])
        } else {
            for (idx, item) in items.enumerated() {
                lines.append("\(idx + 1). \(item)")
            }
        }
    }

    private func appendFlatTranscript(_ segments: [SpeakerSegment], to lines: inout [String]) {
        if segments.isEmpty {
            lines.append("（无逐字稿）")
        } else {
            for segment in segments {
                let startTS = Self.formatTimestamp(segment.start)
                let endTS = Self.formatTimestamp(segment.end)
                let timeLabel = (segment.end > segment.start + 0.5 && endTS != startTS)
                    ? "\(startTS) - \(endTS)"
                    : startTS
                lines.append("**\(segment.speaker)** `[\(timeLabel)]`")
                lines.append("")
                for paragraph in Self.splitIntoReadableParagraphs(segment.text) {
                    lines.append(paragraph)
                    lines.append("")
                }
            }
        }
    }

    /// Splits long spoken turns into readable natural paragraphs using deterministic punctuation & transition cues (0 tokens).
    public static func splitIntoReadableParagraphs(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        let blocks = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var allParagraphs: [String] = []
        for block in blocks {
            if block.count <= 300 {
                allParagraphs.append(block)
                continue
            }
            allParagraphs.append(contentsOf: splitLongBlockIntoParagraphs(block))
        }
        return allParagraphs
    }

    private static let paragraphTransitionPrefixes: [String] = [
        "第二个", "第三个", "第四个", "另外", "还有一个", "回到", "换句话说",
        "接下来", "但是", "不过", "所以我觉得", "所以回到", "总之", "那关于",
        "其实回到", "第一，", "第二，", "第三，", "首先", "其次", "最后",
    ]

    private static func splitLongBlockIntoParagraphs(_ block: String) -> [String] {
        let rawSentences = splitIntoCompleteSentences(block)
        var sentences: [String] = []
        for sentence in rawSentences {
            if sentence.count > 350 {
                sentences.append(contentsOf: splitLongSentenceByComma(sentence, targetLength: 220, hardLimit: 350))
            } else {
                sentences.append(sentence)
            }
        }

        guard !sentences.isEmpty else { return [block] }

        var paragraphs: [String] = []
        var current = ""

        for sentence in sentences {
            let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if current.isEmpty {
                current = trimmed
                continue
            }

            let isTransition = paragraphTransitionPrefixes.contains { trimmed.hasPrefix($0) }
            if (current.count >= 120 && isTransition) || current.count >= 220 {
                paragraphs.append(current)
                current = trimmed
            } else {
                current += trimmed
            }
        }
        if !current.isEmpty {
            paragraphs.append(current)
        }

        if paragraphs.count >= 2, let last = paragraphs.last, last.count < 60 {
            paragraphs.removeLast()
            paragraphs[paragraphs.count - 1] += last
        }
        return paragraphs
    }

    private static func splitIntoCompleteSentences(_ text: String) -> [String] {
        let endPunct: Set<Character> = ["。", "？", "！", "；"]
        let trailingClosers: Set<Character> = ["”", "’", "」", "』", "）", ")"]
        let chars = Array(text)
        var sentences: [String] = []
        var buffer = ""
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            buffer.append(ch)
            if endPunct.contains(ch) {
                var j = i + 1
                while j < chars.count && trailingClosers.contains(chars[j]) {
                    buffer.append(chars[j])
                    j += 1
                }
                let sentence = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty {
                    sentences.append(sentence)
                }
                buffer.removeAll(keepingCapacity: true)
                i = j
                continue
            }
            i += 1
        }
        let remainder = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty {
            sentences.append(remainder)
        }
        return sentences
    }

    private static func splitLongSentenceByComma(_ sentence: String, targetLength: Int, hardLimit: Int) -> [String] {
        let commaPunct: Set<Character> = ["，", ","]
        var clauses: [String] = []
        var buffer = ""
        for ch in sentence {
            buffer.append(ch)
            if commaPunct.contains(ch) {
                clauses.append(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        if !buffer.isEmpty {
            clauses.append(buffer)
        }
        guard clauses.count > 1 else { return [sentence] }

        var parts: [String] = []
        var current = ""
        for clause in clauses {
            if !current.isEmpty && (current.count >= targetLength || current.count + clause.count > hardLimit) {
                parts.append(current)
                current = clause
            } else {
                current += clause
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }

    public static func sanitizeFilename(_ rawTitle: String, maxLength: Int = 80) -> String {
        let invalidCharacters = CharacterSet(charactersIn: "/:\\?*\"<>|\n\r\t")
        let replaced = rawTitle.unicodeScalars.map { scalar -> Character in
            if invalidCharacters.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        }
        let collapsed = String(replaced)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        let truncated = String(collapsed.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated.isEmpty ? "Untitled" : truncated
    }

    private func formatDate(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours)小时\(minutes)分\(secs)秒"
        } else if minutes > 0 {
            return "\(minutes)分\(secs)秒"
        } else {
            return "\(secs)秒"
        }
    }

    private static func formatTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let minutes = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", minutes, secs)
    }

    private static func categoryDisplayName(_ category: RecordingCategory) -> String {
        switch category {
        case .personalNote: return "个人速记"
        case .oneOnOne: return "1v1 沟通"
        case .meeting: return "多人会议"
        case .lecture: return "讲座学习"
        }
    }
}
