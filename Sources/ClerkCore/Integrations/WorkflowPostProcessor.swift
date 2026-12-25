import Foundation

public struct ParsedChunkDialogue: Sendable, Equatable {
    public let sections: [OrganizedSection]
    public let notes: String

    public init(sections: [OrganizedSection], notes: String) {
        self.sections = sections
        self.notes = notes
    }
}

public enum LightweightDialogueParser {
    private static let dialogueMarker = "===DIALOGUE==="
    private static let notesMarker = "===NOTES==="

    public static func parse(_ rawResponse: String) -> ParsedChunkDialogue {
        let normalized = rawResponse
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else {
            return ParsedChunkDialogue(sections: [], notes: "")
        }

        let dialoguePart: String
        let notesPart: String

        if let notesRange = normalized.range(of: notesMarker) {
            let beforeNotes = String(normalized[..<notesRange.lowerBound])
            dialoguePart = stripLeadingDialogueMarker(beforeNotes)
            notesPart = String(normalized[notesRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            dialoguePart = stripLeadingDialogueMarker(normalized)
            notesPart = ""
        }

        let sections = parseSections(dialoguePart)
        return ParsedChunkDialogue(sections: sections, notes: notesPart)
    }

    private static func stripLeadingDialogueMarker(_ text: String) -> String {
        if let markerRange = text.range(of: dialogueMarker) {
            return String(text[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSections(_ text: String) -> [OrganizedSection] {
        var sections: [OrganizedSection] = []
        var currentTitle: String?
        var currentTimeRange: String?
        var currentTurns: [OrganizedTurn] = []

        var activeTurnSpeaker: String?
        var activeTurnTime: String?
        var activeTurnLines: [String] = []

        func flushTurn() {
            guard let speaker = activeTurnSpeaker else { return }
            let content = activeTurnLines
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                currentTurns.append(OrganizedTurn(
                    speaker: speaker,
                    timeRange: activeTurnTime?.nilIfEmpty,
                    content: content
                ))
            }
            activeTurnSpeaker = nil
            activeTurnTime = nil
            activeTurnLines.removeAll(keepingCapacity: true)
        }

        func flushSection() {
            flushTurn()
            guard !currentTurns.isEmpty else {
                currentTitle = nil
                currentTimeRange = nil
                return
            }
            let title = currentTitle?.nilIfEmpty ?? "对话段落"
            sections.append(OrganizedSection(
                title: title,
                timeRange: currentTimeRange?.nilIfEmpty,
                turns: currentTurns
            ))
            currentTitle = nil
            currentTimeRange = nil
            currentTurns.removeAll(keepingCapacity: true)
        }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") {
                continue
            }

            if let header = parseSectionHeader(line) {
                flushSection()
                currentTitle = header.title
                currentTimeRange = header.timeRange
                continue
            }

            if let turn = parseTurnStart(line) {
                flushTurn()
                activeTurnSpeaker = turn.speaker
                activeTurnTime = turn.timeRange
                if !turn.content.isEmpty {
                    activeTurnLines.append(turn.content)
                }
                continue
            }

            if activeTurnSpeaker != nil {
                activeTurnLines.append(line)
            }
        }

        flushSection()
        return sections
    }

    private static func parseSectionHeader(_ line: String) -> (title: String, timeRange: String?)? {
        let trimmed: String
        if line.hasPrefix("### ") {
            trimmed = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("## ") {
            trimmed = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else {
            return nil
        }
        guard !trimmed.isEmpty else { return nil }

        if let pipeIndex = trimmed.lastIndex(of: "|") {
            let titlePart = String(trimmed[..<pipeIndex]).trimmingCharacters(in: .whitespaces)
            let timePart = String(trimmed[trimmed.index(after: pipeIndex)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " []`"))
            if !titlePart.isEmpty {
                return (titlePart, timePart.nilIfEmpty)
            }
        }

        if let open = trimmed.lastIndex(of: "["),
           let close = trimmed.lastIndex(of: "]"),
           open < close,
           close == trimmed.index(before: trimmed.endIndex) {
            let titlePart = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
            let timePart = String(trimmed[trimmed.index(after: open) ..< close]).trimmingCharacters(in: .whitespaces)
            if !titlePart.isEmpty {
                return (titlePart, timePart.nilIfEmpty)
            }
        }

        return (trimmed, nil)
    }

    static func parseTurnStart(_ line: String) -> (speaker: String, timeRange: String?, content: String)? {
        let pattern = #"^@?(S\d+)\s*(?:\[([^\]]+)\])?\s*[:：]\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let nsRange = NSRange(line.startIndex ..< line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, options: [], range: nsRange),
              let speakerRange = Range(match.range(at: 1), in: line),
              let contentRange = Range(match.range(at: 3), in: line) else {
            return nil
        }
        let speaker = String(line[speakerRange]).trimmingCharacters(in: .whitespaces)
        let timeRange = Range(match.range(at: 2), in: line).map {
            String(line[$0]).trimmingCharacters(in: .whitespaces)
        }
        let content = String(line[contentRange]).trimmingCharacters(in: .whitespaces)
        return (speaker, timeRange?.nilIfEmpty, content)
    }
}

public struct ProofreadTurn: Sendable, Equatable {
    public let speaker: String
    public let timeRange: String?
    public let content: String

    public init(speaker: String, timeRange: String?, content: String) {
        self.speaker = speaker
        self.timeRange = timeRange
        self.content = content
    }
}

public struct ParsedProofreadChunk: Sendable, Equatable {
    public let turns: [ProofreadTurn]
    public let clues: String

    public init(turns: [ProofreadTurn], clues: String) {
        self.turns = turns
        self.clues = clues
    }
}

public enum ProofreadTranscriptParser {
    private static let transcriptMarker = "===TRANSCRIPT==="
    private static let cluesMarker = "===CLUES==="
    private static let legacyDialogueMarker = "===DIALOGUE==="
    private static let legacyNotesMarker = "===NOTES==="

    public static func parse(_ rawResponse: String) -> ParsedProofreadChunk {
        let normalized = rawResponse
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else {
            return ParsedProofreadChunk(turns: [], clues: "")
        }

        let transcriptPart: String
        let cluesPart: String

        if let markerRange = normalized.range(of: cluesMarker) {
            transcriptPart = stripLeadingMarker(String(normalized[..<markerRange.lowerBound]), markers: [transcriptMarker, legacyDialogueMarker])
            cluesPart = String(normalized[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let legacyRange = normalized.range(of: legacyNotesMarker) {
            transcriptPart = stripLeadingMarker(String(normalized[..<legacyRange.lowerBound]), markers: [transcriptMarker, legacyDialogueMarker])
            cluesPart = String(normalized[legacyRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            transcriptPart = stripLeadingMarker(normalized, markers: [transcriptMarker, legacyDialogueMarker])
            cluesPart = ""
        }

        var turns: [ProofreadTurn] = []
        var activeSpeaker: String?
        var activeTime: String?
        var activeLines: [String] = []

        func flush() {
            guard let speaker = activeSpeaker else { return }
            let content = activeLines
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty {
                turns.append(ProofreadTurn(speaker: speaker, timeRange: activeTime?.nilIfEmpty, content: content))
            }
            activeSpeaker = nil
            activeTime = nil
            activeLines.removeAll(keepingCapacity: true)
        }

        for rawLine in transcriptPart.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") {
                continue
            }
            if line.hasPrefix("## ") || line.hasPrefix("### ") {
                continue
            }
            if let turn = LightweightDialogueParser.parseTurnStart(line) {
                flush()
                activeSpeaker = turn.speaker
                activeTime = turn.timeRange
                if !turn.content.isEmpty {
                    activeLines.append(turn.content)
                }
                continue
            }
            if activeSpeaker != nil {
                activeLines.append(line)
            }
        }
        flush()

        return ParsedProofreadChunk(turns: turns, clues: cluesPart)
    }

    private static func stripLeadingMarker(_ text: String, markers: [String]) -> String {
        for marker in markers {
            if let range = text.range(of: marker) {
                return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct ParsedMeetingSummaryResponse: Sendable, Equatable {
    public let metaJSON: String
    public let discussionMarkdown: String

    public init(metaJSON: String, discussionMarkdown: String) {
        self.metaJSON = metaJSON
        self.discussionMarkdown = discussionMarkdown
    }
}

public enum MeetingSummaryResponseParser {
    private static let metaMarker = "===META==="
    private static let discussionMarker = "===DISCUSSION==="

    public static func parse(_ rawResponse: String) -> ParsedMeetingSummaryResponse {
        let normalized = rawResponse
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else {
            return ParsedMeetingSummaryResponse(metaJSON: "", discussionMarkdown: "")
        }

        let metaRaw: String
        let discussionRaw: String

        if let discRange = normalized.range(of: discussionMarker) {
            let before = String(normalized[..<discRange.lowerBound])
            metaRaw = stripMarker(before, marker: metaMarker)
            discussionRaw = String(normalized[discRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            metaRaw = stripMarker(normalized, marker: metaMarker)
            discussionRaw = ""
        }

        return ParsedMeetingSummaryResponse(
            metaJSON: stripCodeFence(metaRaw),
            discussionMarkdown: discussionRaw
        )
    }

    private static func stripMarker(_ text: String, marker: String) -> String {
        if let range = text.range(of: marker) {
            return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripCodeFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: "\n")
        if !lines.isEmpty { lines.removeFirst() }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public final class WorkflowPostProcessor: PostProcessor {
    public let id = "workflow"

    /// Built-in protected terms; users configure domain-specific protected terms via `AIConfig.domainGlossary`.
    public static let protectedDomainTerms: Set<String> = []

    private let client: OpenAICompatibleClient
    private let chunkCharacterLimit: Int
    private let maxConcurrentChunks: Int
    private let summaryPrompt: String
    private let domainGlossary: [String]
    private let allProtectedTerms: Set<String>

    private static let stage2FullTextThreshold = 35_000
    private static let stage2SampleTargetChars = 28_000
    private static let stage3PreMergeGapSeconds: Double = 15.0
    private static let stage3PreMergeMaxChars = 800
    private static let stage3FinalMergeGapSeconds: Double = 30.0
    private static let stage3FinalMergeMaxChars = 1_200
    private static let stage3HeadTailMaxFullChars = 180
    private static let stage3HeadTailEdgeChars = 120
    private static let singlePassSummaryThreshold = 38_000

    public init(
        client: OpenAICompatibleClient,
        chunkCharacterLimit: Int = 15_000,
        maxConcurrentChunks: Int = 4,
        dialoguePrompt: String = DefaultAIPrompts.dialogueOrganizationInstructions,
        summaryPrompt: String = DefaultAIPrompts.summarySynthesisInstructions,
        domainGlossary: [String] = []
    ) {
        _ = dialoguePrompt // Kept for source compatibility; Stages 1-3 are system-managed primitives.
        self.client = client
        self.chunkCharacterLimit = max(500, chunkCharacterLimit)
        self.maxConcurrentChunks = max(1, maxConcurrentChunks)
        let trimmedSummary = summaryPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.summaryPrompt = trimmedSummary.isEmpty ? DefaultAIPrompts.summarySynthesisInstructions : trimmedSummary
        self.domainGlossary = domainGlossary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .uniqued()
        self.allProtectedTerms = Self.protectedDomainTerms.union(self.domainGlossary)
    }

    public func process(
        transcript: AlignedTranscript,
        context: RecordingContext
    ) async throws -> MeetingArtifact {
        guard !transcript.segments.isEmpty else {
            return MeetingArtifact(
                recordingID: context.recordingID,
                title: Self.fallbackTitle(context: context),
                sourceTitle: context.sourceTitle,
                category: .personalNote,
                recordedAt: context.recordedAt,
                duration: context.duration,
                summary: "无有效语音转写内容。",
                actionItems: [],
                decisions: [],
                keyTopics: [],
                cleanedTranscript: [],
                rawTranscript: []
            )
        }

        var editLogs: [String] = ["=== 04b 四段式原语执行日志 ==="]
        let debugURL = Self.resolveDebugDirectoryURL(context.debugOutputDirectory)

        // Step 0: Deterministic pre-cleaning & stable segment indexing
        let compressed = TranscriptCompressor.compress(transcript.segments)
        if let debugURL {
            try? FileManager.default.createDirectory(at: debugURL, withIntermediateDirectories: true)
            try? compressed.formatDebugLog().write(
                to: debugURL.appendingPathComponent("04_compressed_input.log"),
                atomically: true,
                encoding: .utf8
            )
        }

        var workingSegments: [IndexedSegment] = compressed.segments.enumerated().map { idx, seg in
            IndexedSegment(
                id: idx,
                start: seg.start,
                end: seg.end,
                originalSpeaker: seg.speaker,
                canonicalGroup: seg.speaker,
                displaySpeaker: seg.speaker,
                text: seg.text
            )
        }

        // Stage 1: Concurrent ASR correction primitives (never outputs full text)
        let effectiveLimit = chunkCharacterLimit >= 8_000 ? min(chunkCharacterLimit, 12_000) : chunkCharacterLimit
        let stage1Chunks = Self.chunkIndexedSegments(workingSegments, maxCharacters: effectiveLimit)
        let stage1Results = try await runStage1Chunks(
            stage1Chunks,
            context: context,
            language: transcript.language
        )
        let stage1Stats = applyStage1Edits(stage1Results, to: &workingSegments, logs: &editLogs)

        // Stage 2: Global speaker role inference & voiceprint unification
        let knownCompactIDs = Set(compressed.reverseSpeakerMap.keys).sorted(by: TranscriptCompressor.compactSpeakerSort)
        let stage2Result = try await runStage2SpeakerRoles(
            segments: workingSegments,
            knownCompactIDs: knownCompactIDs,
            context: context,
            language: transcript.language
        )
        let stage2Applied = applyStage2Mappings(
            stage2Result,
            knownCompactIDs: knownCompactIDs,
            to: &workingSegments,
            logs: &editLogs
        )

        // Stage 3: Hybrid deterministic pre-merge + targeted LLM rules + final coalesce
        let preMergedTurns = Self.preMergeSegments(
            workingSegments,
            maxGapSeconds: Self.stage3PreMergeGapSeconds,
            maxCharacters: Self.stage3PreMergeMaxChars
        )
        let stage3Result = await runStage3MergeRulesWithFallback(
            turns: preMergedTurns,
            groupCanonicalName: stage2Applied.groupCanonicalName,
            groupMemberIds: stage2Applied.groupMemberIds,
            logs: &editLogs
        )
        let stage3Applied = applyStage3Rules(
            stage3Result,
            preMergedTurns: preMergedTurns,
            groupCanonicalName: stage2Applied.groupCanonicalName,
            groupDisplayName: stage2Applied.groupDisplayName,
            logs: &editLogs
        )

        if let debugURL {
            try? FileManager.default.createDirectory(at: debugURL, withIntermediateDirectories: true)
            try? editLogs.joined(separator: "\n").write(
                to: debugURL.appendingPathComponent("04b_pipeline_edits.log"),
                atomically: true,
                encoding: .utf8
            )
        }

        let cleanedTranscript = stage3Applied.finalSegments
        let proofreadDocumentText = Self.formatTranscriptForSummary(cleanedTranscript)

        // Stage 4: Final meeting summary from clean Document 1
        let summaryOutput = try await synthesizeMeetingSummary(
            proofreadText: proofreadDocumentText,
            compressed: compressed,
            speakerProfiles: stage2Applied.speakerProfiles,
            displaySpeakerMap: stage2Applied.displaySpeakerMap,
            context: context,
            language: transcript.language
        )

        let resolvedTitle = summaryOutput.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let correctionNotes = Self.assembleCorrectionNotes(
            mergeNotes: stage2Result.mergeNotes,
            stage1Stats: stage1Stats,
            stage3Stats: stage3Applied.stats
        )

        return MeetingArtifact(
            recordingID: context.recordingID,
            title: resolvedTitle.isEmpty ? Self.fallbackTitle(context: context) : resolvedTitle,
            sourceTitle: context.sourceTitle,
            category: summaryOutput.category,
            recordedAt: context.recordedAt,
            duration: context.duration,
            summary: summaryOutput.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            actionItems: summaryOutput.actionItems.map {
                ActionItem(
                    description: $0.description,
                    owner: $0.owner?.nilIfEmpty,
                    due: $0.due?.nilIfEmpty
                )
            },
            decisions: summaryOutput.decisions.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            keyTopics: summaryOutput.keyTopics.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            speakerProfiles: stage2Applied.speakerProfiles,
            organizedSections: [],
            summaryDiscussionMarkdown: summaryOutput.discussionMarkdown?.nilIfEmpty,
            correctionNotes: correctionNotes,
            cleanedTranscript: cleanedTranscript,
            rawTranscript: transcript.segments
        )
    }

    // MARK: - Stage 1: Concurrent ASR Edit Primitives

    private func runStage1Chunks(
        _ chunks: [[IndexedSegment]],
        context: RecordingContext,
        language: String
    ) async throws -> [Stage1ChunkResponse] {
        guard !chunks.isEmpty else { return [] }

        var results = Array<Stage1ChunkResponse?>(repeating: nil, count: chunks.count)
        var nextIndex = 0

        try await withThrowingTaskGroup(of: (Int, Stage1ChunkResponse).self) { group in
            let initialCount = min(maxConcurrentChunks, chunks.count)
            for _ in 0 ..< initialCount {
                let idx = nextIndex
                nextIndex += 1
                let chunk = chunks[idx]
                group.addTask {
                    let res = try await self.runStage1Chunk(
                        chunk,
                        chunkIndex: idx + 1,
                        totalChunks: chunks.count,
                        context: context,
                        language: language
                    )
                    return (idx, res)
                }
            }

            while let (idx, res) = try await group.next() {
                results[idx] = res
                if nextIndex < chunks.count {
                    let next = nextIndex
                    nextIndex += 1
                    let chunk = chunks[next]
                    group.addTask {
                        let resNext = try await self.runStage1Chunk(
                            chunk,
                            chunkIndex: next + 1,
                            totalChunks: chunks.count,
                            context: context,
                            language: language
                        )
                        return (next, resNext)
                    }
                }
            }
        }

        return results.compactMap { $0 }
    }

    private func runStage1Chunk(
        _ chunk: [IndexedSegment],
        chunkIndex: Int,
        totalChunks: Int,
        context: RecordingContext,
        language: String
    ) async throws -> Stage1ChunkResponse {
        let chunkText = chunk.map { Self.formatIndexedLine($0) }.joined(separator: "\n")
        let protectedList = allProtectedTerms.sorted().joined(separator: "、")
        let glossarySection: String
        if domainGlossary.isEmpty {
            glossarySection = ""
        } else {
            glossarySection = "\n用户常用专有名词参考词表（遇到发音相近的明显误识别时优先校正为此词表，且严禁改写这些标准词）：\n\(domainGlossary.joined(separator: "、"))\n"
        }

        let systemPrompt = """
        你是专业的中文语音转写（ASR）纠错专家。请通读本段带编号的原始转写，**只输出极简的纠错原语 JSON，严禁输出全文**。

        职责边界（高保真纠错，不润色）：
        - 只修复明显的 ASR 同音错字、专有名词/人名/公司名误识别、被拆散的英文缩写（如 `O T T` -> `OTT`）、明显的无意义重复口吃或纯杂音废句。
        - 保留原始口语节奏与句式，不要改写成书面语，不要总结，不要修改说话人编号。
        \(glossarySection)
        原语规则：
        1. `globalReplacements`：跨多处出现的高频术语/专有名词/人名误识别，提供 `from -> to`（`from` 至少 2 个字符，确保不会误伤其他正常词）。
           **严禁将标准领域术语作为 `from` 进行替换（受保护词表：\(protectedList)）。**
        2. `segmentEdits`：针对单个编号 `segId` 的局部修正：
           - `replace`：将 `target` 原文精确子串替换为 `replacement`（若该词在段内重复出现，请在 `target` 中带上前后 2~4 个字作锚点）。
           - `delete`：删除 `target` 原文精确子串（无意义卡顿/重复词，`replacement` 填空字符串）。
           - `drop`：仅用于整句纯杂音、毫无语义的废句（`target` 和 `replacement` 填空字符串）。
           - `rewrite`：**严格限用**，仅当 ≤120 字的短句 ASR 严重崩坏、逐词替换反而更长时才使用（`target` 填空字符串）。

        原则：宁缺毋滥。发音含糊但无法确定原意处保持原文，严禁脑补。严格按 JSON Schema 输出。
        """

        let userPrompt = "原始录音：\(context.sourceTitle ?? "无") | 语言：\(language) | 第 \(chunkIndex)/\(totalChunks) 段\n\n\(chunkText)"

        let schema = JSONSchemaDefinition(
            name: "stage1_asr_edits",
            schema: [
                "type": .string("object"),
                "properties": .object([
                    "globalReplacements": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "from": .object(["type": .string("string")]),
                                "to": .object(["type": .string("string")]),
                                "reason": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("from"), .string("to"), .string("reason")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                    "segmentEdits": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "segId": .object(["type": .string("integer")]),
                                "op": .object([
                                    "type": .string("string"),
                                    "enum": .array([.string("replace"), .string("delete"), .string("drop"), .string("rewrite")]),
                                ]),
                                "target": .object(["type": .string("string")]),
                                "replacement": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("segId"), .string("op"), .string("target"), .string("replacement")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                ]),
                "required": .array([.string("globalReplacements"), .string("segmentEdits")]),
                "additionalProperties": .bool(false),
            ]
        )

        return try await client.completeStructured(
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: userPrompt),
            ],
            schema: schema,
            temperature: 0.1,
            stage: "stage1_asr_edits_chunk_\(chunkIndex)"
        )
    }

    private func applyStage1Edits(
        _ results: [Stage1ChunkResponse],
        to workingSegments: inout [IndexedSegment],
        logs: inout [String]
    ) -> Stage1ApplyStats {
        var segApplied = 0
        var segSkipped = 0
        var segDropped = 0

        logs.append("")
        logs.append("--- Stage 1: ASR 纠错原语应用 ---")
        for (chunkIdx, res) in results.enumerated() {
            logs.append("Chunk \(chunkIdx + 1): \(res.globalReplacements.count) global rules, \(res.segmentEdits.count) segment edits")
            for edit in res.segmentEdits {
                guard edit.segId >= 0, edit.segId < workingSegments.count else {
                    segSkipped += 1
                    logs.append("  [SKIP] invalid segId=\(edit.segId) op=\(edit.op)")
                    continue
                }
                if workingSegments[edit.segId].dropped {
                    segSkipped += 1
                    logs.append("  [SKIP] segId=\(edit.segId) already dropped op=\(edit.op)")
                    continue
                }
                switch edit.op {
                case "drop":
                    workingSegments[edit.segId].dropped = true
                    segApplied += 1
                    segDropped += 1
                    logs.append("  [DROP] #\(edit.segId): \(workingSegments[edit.segId].text.prefix(60))")
                case "rewrite":
                    let origLen = workingSegments[edit.segId].text.count
                    let repl = edit.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
                    if origLen <= 200 && !repl.isEmpty {
                        let before = workingSegments[edit.segId].text
                        workingSegments[edit.segId].text = repl
                        segApplied += 1
                        logs.append("  [REWRITE] #\(edit.segId): '\(before)' -> '\(repl)'")
                    } else {
                        segSkipped += 1
                        logs.append("  [SKIP] #\(edit.segId) rewrite rejected (origLen=\(origLen))")
                    }
                case "replace":
                    let target = edit.target
                    guard !target.isEmpty, workingSegments[edit.segId].text.contains(target) else {
                        segSkipped += 1
                        logs.append("  [SKIP] #\(edit.segId) replace target not found: '\(target)'")
                        continue
                    }
                    workingSegments[edit.segId].text = workingSegments[edit.segId].text.replacingOccurrences(of: target, with: edit.replacement)
                    segApplied += 1
                    logs.append("  [REPLACE] #\(edit.segId): '\(target)' -> '\(edit.replacement)'")
                case "delete":
                    let target = edit.target
                    guard !target.isEmpty, workingSegments[edit.segId].text.contains(target) else {
                        segSkipped += 1
                        logs.append("  [SKIP] #\(edit.segId) delete target not found: '\(target)'")
                        continue
                    }
                    workingSegments[edit.segId].text = workingSegments[edit.segId].text.replacingOccurrences(of: target, with: "")
                    segApplied += 1
                    logs.append("  [DELETE] #\(edit.segId): '\(target)'")
                default:
                    segSkipped += 1
                    logs.append("  [SKIP] #\(edit.segId) unknown op='\(edit.op)'")
                }
            }
        }

        // Deduplicate & apply global replacements (longest `from` first, respecting protected terms)
        var dedupGlobal: [String: Stage1GlobalReplacement] = [:]
        for res in results {
            for item in res.globalReplacements {
                let from = item.from.trimmingCharacters(in: .whitespacesAndNewlines)
                let to = item.to.trimmingCharacters(in: .whitespacesAndNewlines)
                guard from.count >= 2, !to.isEmpty, from != to else {
                    logs.append("  [REJECT-GLOBAL] '\(from)' -> '\(to)' (invalid)")
                    continue
                }
                guard !allProtectedTerms.contains(from) else {
                    logs.append("  [REJECT-GLOBAL] '\(from)' -> '\(to)' (protected term)")
                    continue
                }
                if dedupGlobal[from] == nil {
                    dedupGlobal[from] = Stage1GlobalReplacement(from: from, to: to, reason: item.reason)
                }
            }
        }

        let sortedGlobal = dedupGlobal.values.sorted { $0.from.count > $1.from.count }
        var globalHits: [(from: String, to: String, hits: Int)] = []
        var totalGlobalHits = 0
        for rule in sortedGlobal {
            var hits = 0
            for idx in workingSegments.indices where !workingSegments[idx].dropped {
                let parts = workingSegments[idx].text.components(separatedBy: rule.from)
                if parts.count > 1 {
                    hits += parts.count - 1
                    workingSegments[idx].text = parts.joined(separator: rule.to)
                }
            }
            if hits > 0 {
                globalHits.append((from: rule.from, to: rule.to, hits: hits))
                totalGlobalHits += hits
                logs.append("  [GLOBAL] '\(rule.from)' -> '\(rule.to)' (\(hits) hits)")
            }
        }

        // Drop segments that became whitespace-only after edits
        for idx in workingSegments.indices {
            workingSegments[idx].text = workingSegments[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if workingSegments[idx].text.isEmpty && !workingSegments[idx].dropped {
                workingSegments[idx].dropped = true
                segDropped += 1
            }
        }

        // Safety net: if somehow all segments got dropped, restore original non-empty state won't be needed if Stage 1 obeys prompt.
        logs.append("Stage 1 summary: segApplied=\(segApplied), segSkipped=\(segSkipped), segDropped=\(segDropped), globalHits=\(totalGlobalHits)")
        return Stage1ApplyStats(
            segApplied: segApplied,
            segSkipped: segSkipped,
            segDropped: segDropped,
            totalGlobalHits: totalGlobalHits,
            globalHits: globalHits
        )
    }

    // MARK: - Stage 2: Global Speaker Role Inference & Voiceprint Unification

    private func runStage2SpeakerRoles(
        segments: [IndexedSegment],
        knownCompactIDs: [String],
        context: RecordingContext,
        language: String
    ) async throws -> Stage2SpeakerRolesResponse {
        let active = segments.filter { !$0.dropped }
        let speakerStats = knownCompactIDs.map { sid -> String in
            let segs = active.filter { $0.originalSpeaker == sid }
            let dur = Int(segs.reduce(0.0) { $0 + max(0, $1.end - $1.start) }.rounded())
            let chars = segs.reduce(0) { $0 + $1.text.count }
            return "- \(sid): \(segs.count) 段, 累计约 \(dur) 秒, 约 \(chars) 字"
        }.joined(separator: "\n")

        let stage2Text = Self.buildStage2TranscriptView(active, knownCompactIDs: knownCompactIDs)

        let systemPrompt = """
        你是专业的会议说话人识别与声纹纠偏专家。请通读纠错后的对话，**只输出 speaker -> 角色/归并组 的 JSON 映射，严禁输出正文**。

        要求：
        1. `speakerMappings` 必须覆盖全部短编号（S0、S1...）。
        2. 根据称呼、自称、话题归属、主导权、跨编号句子连续性（如上一句说到一半被切到另一个编号续接）判断是否发生了声纹漂移误拆分。
        3. 若多个编号实为同一人，赋予**完全相同的 `canonicalGroup`（如 `G1`、`G2`）和完全相同的 `inferredName`**（≤18 字；无法 100% 确定时加“（疑似）”），并在 `roleDescription` 说明角色职责及归并依据。
        4. `mergeNotes` 简洁总结声纹归并判断和依据（无则填空字符串）。
        5. 严格按 JSON Schema 输出，严禁编造事实或姓名。
        """

        let userPrompt = """
        原始录音：\(context.sourceTitle ?? "无") | 时长：\(Self.formatDuration(context.duration)) | 语言：\(language)

        说话人统计：
        \(speakerStats)

        纠错后对话内容：
        \(stage2Text)
        """

        let schema = JSONSchemaDefinition(
            name: "stage2_speaker_roles",
            schema: [
                "type": .string("object"),
                "properties": .object([
                    "speakerMappings": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "speakerId": .object(["type": .string("string")]),
                                "canonicalGroup": .object(["type": .string("string")]),
                                "inferredName": .object(["type": .string("string")]),
                                "roleDescription": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("speakerId"), .string("canonicalGroup"), .string("inferredName"), .string("roleDescription")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                    "mergeNotes": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("speakerMappings"), .string("mergeNotes")]),
                "additionalProperties": .bool(false),
            ]
        )

        return try await client.completeStructured(
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: userPrompt),
            ],
            schema: schema,
            temperature: 0.1,
            stage: "stage2_speaker_roles"
        )
    }

    private func applyStage2Mappings(
        _ result: Stage2SpeakerRolesResponse,
        knownCompactIDs: [String],
        to workingSegments: inout [IndexedSegment],
        logs: inout [String]
    ) -> Stage2AppliedMappings {
        var groupCanonicalName: [String: String] = [:]
        var groupMemberIds: [String: [String]] = [:]
        var mappingBySpeaker: [String: Stage2SpeakerMapping] = [:]

        for mapping in result.speakerMappings {
            let sid = mapping.speakerId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else { continue }
            let group = mapping.canonicalGroup.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? sid
            if groupCanonicalName[group] == nil {
                let name = mapping.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
                groupCanonicalName[group] = name.isEmpty ? group : name
            }
            groupMemberIds[group, default: []].append(sid)
            mappingBySpeaker[sid] = Stage2SpeakerMapping(
                speakerId: sid,
                canonicalGroup: group,
                inferredName: groupCanonicalName[group] ?? sid,
                roleDescription: mapping.roleDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        // Guarantee every known speaker ID has a profile
        var speakerProfiles: [SpeakerProfile] = []
        var speakerToGroup: [String: String] = [:]
        for sid in knownCompactIDs {
            if let mapped = mappingBySpeaker[sid] {
                speakerToGroup[sid] = mapped.canonicalGroup
                speakerProfiles.append(SpeakerProfile(
                    id: sid,
                    inferredName: groupCanonicalName[mapped.canonicalGroup] ?? mapped.inferredName,
                    roleDescription: mapped.roleDescription
                ))
            } else {
                speakerToGroup[sid] = sid
                groupCanonicalName[sid] = sid
                groupMemberIds[sid, default: []].append(sid)
                speakerProfiles.append(SpeakerProfile(id: sid, inferredName: sid, roleDescription: ""))
            }
        }

        var groupDisplayName: [String: String] = [:]
        for (group, members) in groupMemberIds {
            let sortedMembers = members.uniqued().sorted(by: TranscriptCompressor.compactSpeakerSort)
            let name = groupCanonicalName[group] ?? group
            if name == sortedMembers.joined(separator: "/") {
                groupDisplayName[group] = name
            } else {
                groupDisplayName[group] = "\(name)（\(sortedMembers.joined(separator: "/"))）"
            }
        }

        let displaySpeakerMap = Self.buildUnifiedDisplaySpeakerMap(
            profiles: speakerProfiles,
            knownCompactIDs: Set(knownCompactIDs)
        )

        for idx in workingSegments.indices {
            let orig = workingSegments[idx].originalSpeaker
            let group = speakerToGroup[orig] ?? orig
            workingSegments[idx].canonicalGroup = group
            workingSegments[idx].displaySpeaker = groupDisplayName[group] ?? displaySpeakerMap[orig] ?? orig
        }

        logs.append("")
        logs.append("--- Stage 2: 说话人角色判定与归并 ---")
        for group in groupCanonicalName.keys.sorted() {
            let label = groupDisplayName[group] ?? group
            logs.append("  \(group) -> \(label)")
        }
        if !result.mergeNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logs.append("  说明: \(result.mergeNotes.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        return Stage2AppliedMappings(
            speakerProfiles: speakerProfiles,
            groupCanonicalName: groupCanonicalName,
            groupMemberIds: groupMemberIds,
            groupDisplayName: groupDisplayName,
            displaySpeakerMap: displaySpeakerMap
        )
    }

    // MARK: - Stage 3: Hybrid Merge & Local Reattribution

    private func runStage3MergeRulesWithFallback(
        turns: [TurnSegment],
        groupCanonicalName: [String: String],
        groupMemberIds: [String: [String]],
        logs: inout [String]
    ) async -> Stage3MergeRulesResponse {
        guard turns.count >= 2 else {
            return Stage3MergeRulesResponse(reassign: [], drop: [], merge: [])
        }

        let groupLegend = groupCanonicalName.keys.sorted().map { group in
            let members = (groupMemberIds[group] ?? []).uniqued().sorted(by: TranscriptCompressor.compactSpeakerSort)
            return "- \(group) = \(groupCanonicalName[group] ?? group) (原编号: \(members.joined(separator: "/")))"
        }.joined(separator: "\n")

        let turnView = turns.map { turn -> String in
            let startStr = TranscriptCompressor.formatCompactTimestamp(turn.start)
            let endStr = TranscriptCompressor.formatCompactTimestamp(turn.end)
            let preview = Self.headTailPreview(
                turn.text,
                maxFull: Self.stage3HeadTailMaxFullChars,
                edge: Self.stage3HeadTailEdgeChars
            )
            let lenTag = turn.text.count > Self.stage3HeadTailMaxFullChars ? " | \(turn.text.count)字" : ""
            return "[T\(turn.id) \(startStr)-\(endStr) \(turn.canonicalGroup)\(lenTag)] \(preview)"
        }.joined(separator: "\n")

        let systemPrompt = """
        你是专业的对话轮次规整专家。以下是已完成全局声纹归并和同人短间隔预合并的对话轮次（长段已做首尾截取，保留边界衔接信息）。
        **只输出极简的局部修正/合并规则 JSON，严禁输出正文。**

        原语规则：
        1. `reassign`：**局部单句声纹纠偏**。当某个 `T#` 明显是上一句未说完的半句、或语法/语义上显然属于相邻说话人（例如串音误标），将其改派到正确的 `canonicalGroup`（必须是图例中存在的 `G*`）。
        2. `drop`：删除打断主讲人连续发言的无意义短附和/纯杂音（如夹在长段中间的“嗯嗯”“对”）。保留有实质表态意义的回应（如明确的同意方案、反驳、提问）。
        3. `merge`：显式指定应合并为同一段的相邻轮次（通常是 `drop` 或 `reassign` 后自然衔接的同一人发言）。

        原则：只修明确错误，宁缺毋滥。严格按 JSON Schema 输出。
        """

        let userPrompt = """
        归并组图例：
        \(groupLegend)

        对话轮次视图（共 \(turns.count) 轮）：
        \(turnView)
        """

        let schema = JSONSchemaDefinition(
            name: "stage3_merge_rules",
            schema: [
                "type": .string("object"),
                "properties": .object([
                    "reassign": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "turnIds": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                                "toGroup": .object(["type": .string("string")]),
                                "reason": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("turnIds"), .string("toGroup"), .string("reason")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                    "drop": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "turnIds": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                                "reason": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("turnIds"), .string("reason")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                    "merge": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "turnIds": .object(["type": .string("array"), "items": .object(["type": .string("integer")])]),
                                "reason": .object(["type": .string("string")]),
                            ]),
                            "required": .array([.string("turnIds"), .string("reason")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                ]),
                "required": .array([.string("reassign"), .string("drop"), .string("merge")]),
                "additionalProperties": .bool(false),
            ]
        )

        do {
            return try await client.completeStructured(
                messages: [
                    ChatMessage(role: "system", content: systemPrompt),
                    ChatMessage(role: "user", content: userPrompt),
                ],
                schema: schema,
                temperature: 0.1,
                stage: "stage3_merge_rules"
            )
        } catch is CancellationError {
            return Stage3MergeRulesResponse(reassign: [], drop: [], merge: [])
        } catch {
            logs.append("")
            logs.append("--- Stage 3B fallback ---")
            logs.append("Stage 3B LLM 规则调用异常，已降级保留 Step 3A 预合并结果: \(error.localizedDescription)")
            return Stage3MergeRulesResponse(reassign: [], drop: [], merge: [])
        }
    }

    private func applyStage3Rules(
        _ result: Stage3MergeRulesResponse,
        preMergedTurns: [TurnSegment],
        groupCanonicalName: [String: String],
        groupDisplayName: [String: String],
        logs: inout [String]
    ) -> (finalSegments: [SpeakerSegment], stats: Stage3ApplyStats) {
        var turns = preMergedTurns
        let validGroups = Set(groupCanonicalName.keys)
        var dropApplied = 0
        var reassignApplied = 0
        var mergeApplied = 0
        var skipped = 0

        logs.append("")
        logs.append("--- Stage 3: 混合段落合并与局部声纹纠偏 ---")
        logs.append("Pre-merged turns: \(preMergedTurns.count)")

        // 1. Apply drops
        for rule in result.drop {
            for tid in rule.turnIds {
                guard tid >= 0, tid < turns.count, !turns[tid].dropped else {
                    skipped += 1
                    continue
                }
                turns[tid].dropped = true
                dropApplied += 1
                logs.append("  [DROP] T\(tid) (\(turns[tid].canonicalGroup)): '\(turns[tid].text.prefix(40))'")
            }
        }

        // 2. Apply reassigns
        for rule in result.reassign {
            let targetGroup = rule.toGroup.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validGroups.contains(targetGroup) else {
                skipped += rule.turnIds.count
                logs.append("  [SKIP-REASSIGN] invalid toGroup='\(targetGroup)'")
                continue
            }
            for tid in rule.turnIds {
                guard tid >= 0, tid < turns.count, !turns[tid].dropped else {
                    skipped += 1
                    continue
                }
                let prev = turns[tid].canonicalGroup
                if prev != targetGroup {
                    turns[tid].canonicalGroup = targetGroup
                    reassignApplied += 1
                    logs.append("  [REASSIGN] T\(tid): \(prev) -> \(targetGroup) | '\(turns[tid].text.prefix(40))'")
                }
            }
        }

        // 3. Apply explicit merges (preserving contiguous order)
        var mergedTurns: [TurnSegment] = []
        var consumedIds = Set<Int>()
        var mergeStartMap: [Int: [Int]] = [:]
        for rule in result.merge {
            let valid = rule.turnIds.sorted().uniqued().filter { $0 >= 0 && $0 < turns.count && !turns[$0].dropped }
            if valid.count >= 2, let first = valid.first, mergeStartMap[first] == nil {
                mergeStartMap[first] = valid
            }
        }

        for turn in turns where !turn.dropped {
            if consumedIds.contains(turn.id) { continue }
            if let groupIds = mergeStartMap[turn.id] {
                var acc = turn
                var joined = 1
                for otherId in groupIds.dropFirst() {
                    if !turns[otherId].dropped && !consumedIds.contains(otherId) {
                        acc.end = max(acc.end, turns[otherId].end)
                        acc.sourceSegmentIds.append(contentsOf: turns[otherId].sourceSegmentIds)
                        acc.text = Self.joinChineseSentences(acc.text, turns[otherId].text)
                        consumedIds.insert(otherId)
                        joined += 1
                    }
                }
                if joined >= 2 {
                    mergeApplied += 1
                    logs.append("  [MERGE] \(groupIds.map { "T\($0)" }.joined(separator: "+")) -> \(acc.canonicalGroup)")
                }
                mergedTurns.append(acc)
            } else {
                mergedTurns.append(turn)
            }
        }

        // 4. Final deterministic coalesce (same canonicalGroup, gap <= 30s, maxChars <= 1200)
        var finalSegments: [SpeakerSegment] = []
        var finalGroups: [String] = []
        for turn in mergedTurns {
            let speakerLabel = groupDisplayName[turn.canonicalGroup] ?? turn.canonicalGroup
            if let last = finalSegments.last,
               finalGroups.last == turn.canonicalGroup,
               (turn.start - last.end) <= Self.stage3FinalMergeGapSeconds,
               (last.text.count + turn.text.count) <= Self.stage3FinalMergeMaxChars {
                finalSegments[finalSegments.count - 1] = SpeakerSegment(
                    start: last.start,
                    end: max(last.end, turn.end),
                    speaker: speakerLabel,
                    text: Self.joinChineseSentences(last.text, turn.text)
                )
            } else {
                finalSegments.append(SpeakerSegment(
                    start: turn.start,
                    end: max(turn.start, turn.end),
                    speaker: speakerLabel,
                    text: turn.text
                ))
                finalGroups.append(turn.canonicalGroup)
            }
        }

        logs.append("Stage 3 summary: \(preMergedTurns.count) -> \(finalSegments.count) turns, drop=\(dropApplied), reassign=\(reassignApplied), merge=\(mergeApplied), skipped=\(skipped)")
        return (
            finalSegments: finalSegments,
            stats: Stage3ApplyStats(
                dropApplied: dropApplied,
                reassignApplied: reassignApplied,
                mergeApplied: mergeApplied,
                skipped: skipped
            )
        )
    }

    // MARK: - Stage 4: Meeting Summary from Clean Proofread Transcript

    private func synthesizeMeetingSummary(
        proofreadText: String,
        compressed: CompressedTranscript,
        speakerProfiles: [SpeakerProfile],
        displaySpeakerMap: [String: String],
        context: RecordingContext,
        language: String
    ) async throws -> SynthesizedSummaryOutput {
        let speakerSummaryLines = Self.formatSpeakerOverview(
            profiles: speakerProfiles,
            knownCompactIDs: Set(compressed.reverseSpeakerMap.keys),
            displaySpeakerMap: displaySpeakerMap
        )

        if proofreadText.count <= Self.singlePassSummaryThreshold {
            let systemPrompt = """
            \(summaryPrompt)

            【输出格式协议（必须严格遵守，供程序解析）】
            请直接输出以下两部分，不要用外层代码块包裹：

            ===META===
            {"category":"meeting","title":"...","keyTopics":["..."],"summary":"1. 要点一\\n2. 要点二\\n3. 要点三","actionItems":[{"description":"...","owner":null,"due":null}],"decisions":["..."]}

            ===DISCUSSION===
            ### 1. 议题标题 `[MM:SS - MM:SS]`
            （经过结构化总结的讨论要点、关键案例、分歧与结论，而非全文流水账）
            """

            let userPrompt = """
            原始录音名：\(context.sourceTitle ?? "无")
            音频时长：\(Self.formatDuration(context.duration))
            语言：\(language)

            说话人归并清单：
            \(speakerSummaryLines)

            精校对话实录（文档 1，全文）：
            \(proofreadText)
            """

            let raw = try await client.completeChat(
                messages: [
                    ChatMessage(role: "system", content: systemPrompt),
                    ChatMessage(role: "user", content: userPrompt),
                ],
                responseFormat: nil,
                temperature: 0.1,
                stage: "stage4_meeting_summary"
            )

            let parsed = MeetingSummaryResponseParser.parse(raw)
            if let decoded = Self.decodeMeta(parsed.metaJSON) {
                return SynthesizedSummaryOutput(
                    category: decoded.category,
                    title: decoded.title,
                    summary: decoded.summary,
                    actionItems: decoded.actionItems,
                    decisions: decoded.decisions,
                    keyTopics: decoded.keyTopics,
                    discussionMarkdown: parsed.discussionMarkdown.nilIfEmpty
                )
            }
            return SynthesizedSummaryOutput(
                category: speakerProfiles.count <= 1 ? .personalNote : .meeting,
                title: Self.fallbackTitle(context: context),
                summary: "（自动汇总元数据解析异常，请查看下方主题讨论精要与对话实录。）",
                actionItems: [],
                decisions: [],
                keyTopics: [],
                discussionMarkdown: parsed.discussionMarkdown.nilIfEmpty ?? raw.nilIfEmpty
            )
        }

        // Very long recording fallback: split discussion into chunks, then synthesize META
        let textChunks = Self.splitByLines(proofreadText, maxCharacters: 25_000)
        var discussionParts: [String] = []
        for (idx, chunk) in textChunks.enumerated() {
            let systemPrompt = """
            你是一位专业的会议纪要专家。请将本段精校对话实录总结为结构化的「主题讨论精要」章节（Markdown）。
            要求：
            - 按时间顺序与讨论主题使用 `### 议题标题 [MM:SS - MM:SS]` 分章（若发生明显阶段切换请单独分章标明）。
            - 用要点、小标题、关键案例、分歧点与结论呈现，**不要输出全文流水账**。
            - 严格忠实原文，严禁虚构不存在的数字、结论或待办。
            """
            let part = try await client.completeChat(
                messages: [
                    ChatMessage(role: "system", content: systemPrompt),
                    ChatMessage(role: "user", content: "第 \(idx + 1)/\(textChunks.count) 段精校对话实录：\n\(chunk)"),
                ],
                responseFormat: nil,
                temperature: 0.1,
                stage: "stage4_meeting_summary_part_\(idx + 1)"
            )
            discussionParts.append(part.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let combinedDiscussion = discussionParts.filter { !$0.isEmpty }.joined(separator: "\n\n---\n\n")

        let metaSchema = JSONSchemaDefinition(
            name: "meeting_summary_meta",
            schema: [
                "type": .string("object"),
                "properties": .object([
                    "category": .object([
                        "type": .string("string"),
                        "enum": .array([.string("personalNote"), .string("oneOnOne"), .string("meeting"), .string("lecture")]),
                    ]),
                    "title": .object(["type": .string("string")]),
                    "keyTopics": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                    "summary": .object(["type": .string("string")]),
                    "actionItems": .object([
                        "type": .string("array"),
                        "items": .object([
                            "type": .string("object"),
                            "properties": .object([
                                "description": .object(["type": .string("string")]),
                                "owner": .object(["type": .array([.string("string"), .string("null")])]),
                                "due": .object(["type": .array([.string("string"), .string("null")])]),
                            ]),
                            "required": .array([.string("description"), .string("owner"), .string("due")]),
                            "additionalProperties": .bool(false),
                        ]),
                    ]),
                    "decisions": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                ]),
                "required": .array([.string("category"), .string("title"), .string("keyTopics"), .string("summary"), .string("actionItems"), .string("decisions")]),
                "additionalProperties": .bool(false),
            ]
        )

        let meta: SummaryMetaResponse = try await client.completeStructured(
            messages: [
                ChatMessage(role: "system", content: "\(summaryPrompt)\n\n请仅基于以下主题讨论精要提炼全局元数据，严格按 JSON Schema 返回。"),
                ChatMessage(role: "user", content: "原始录音：\(context.sourceTitle ?? "无")\n时长：\(Self.formatDuration(context.duration))\n说话人：\n\(speakerSummaryLines)\n\n主题讨论精要：\n\(combinedDiscussion)"),
            ],
            schema: metaSchema,
            temperature: 0.1,
            stage: "stage4_meeting_summary_meta"
        )

        return SynthesizedSummaryOutput(
            category: meta.category,
            title: meta.title,
            summary: meta.summary,
            actionItems: meta.actionItems,
            decisions: meta.decisions,
            keyTopics: meta.keyTopics,
            discussionMarkdown: combinedDiscussion.nilIfEmpty
        )
    }

    // MARK: - Helpers

    private static func resolveDebugDirectoryURL(_ path: String?) -> URL? {
        guard let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }

    private static func formatIndexedLine(_ seg: IndexedSegment) -> String {
        "[#\(seg.id) \(TranscriptCompressor.formatCompactTimestamp(seg.start)) \(seg.originalSpeaker)] \(seg.text)"
    }

    private static func chunkIndexedSegments(_ segments: [IndexedSegment], maxCharacters: Int) -> [[IndexedSegment]] {
        guard !segments.isEmpty else { return [] }
        let limit = max(1, maxCharacters)
        var chunks: [[IndexedSegment]] = []
        var current: [IndexedSegment] = []
        var currentChars = 0

        for seg in segments {
            let lineLen = formatIndexedLine(seg).count + 1
            if !current.isEmpty && currentChars + lineLen > limit {
                chunks.append(current)
                current = [seg]
                currentChars = lineLen
            } else {
                current.append(seg)
                currentChars += lineLen
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func buildStage2TranscriptView(
        _ active: [IndexedSegment],
        knownCompactIDs: [String]
    ) -> String {
        let fullText = active.map { formatIndexedLine($0) }.joined(separator: "\n")
        if fullText.count <= stage2FullTextThreshold {
            return fullText
        }

        // Stratified per-speaker sampling for very long recordings
        var selectedIDs = Set<Int>()
        for sid in knownCompactIDs {
            let segs = active.filter { $0.originalSpeaker == sid }
            guard !segs.isEmpty else { continue }
            for seg in segs.prefix(4) { selectedIDs.insert(seg.id) }
            for seg in segs.suffix(3) { selectedIDs.insert(seg.id) }
            let mid = segs.count / 2
            selectedIDs.insert(segs[mid].id)
            for seg in segs.sorted(by: { $0.text.count > $1.text.count }).prefix(4) {
                selectedIDs.insert(seg.id)
            }
        }

        var sampled = active.filter { selectedIDs.contains($0.id) }
        var totalChars = sampled.reduce(0) { $0 + formatIndexedLine($1).count + 1 }
        if totalChars < stage2SampleTargetChars {
            for seg in active where !selectedIDs.contains(seg.id) {
                let len = formatIndexedLine(seg).count + 1
                if totalChars + len > stage2SampleTargetChars {
                    break
                }
                selectedIDs.insert(seg.id)
                totalChars += len
            }
            sampled = active.filter { selectedIDs.contains($0.id) }
        }
        return sampled.map { formatIndexedLine($0) }.joined(separator: "\n")
    }

    private static func preMergeSegments(
        _ segments: [IndexedSegment],
        maxGapSeconds: Double,
        maxCharacters: Int
    ) -> [TurnSegment] {
        var turns: [TurnSegment] = []
        for seg in segments where !seg.dropped {
            if let last = turns.last,
               last.canonicalGroup == seg.canonicalGroup,
               (seg.start - last.end) <= maxGapSeconds,
               (last.text.count + seg.text.count) <= maxCharacters {
                turns[turns.count - 1].end = max(last.end, seg.end)
                turns[turns.count - 1].sourceSegmentIds.append(seg.id)
                turns[turns.count - 1].text = joinChineseSentences(last.text, seg.text)
            } else {
                turns.append(TurnSegment(
                    id: turns.count,
                    start: seg.start,
                    end: seg.end,
                    canonicalGroup: seg.canonicalGroup,
                    sourceSegmentIds: [seg.id],
                    text: seg.text
                ))
            }
        }
        return turns
    }

    private static func headTailPreview(_ text: String, maxFull: Int, edge: Int) -> String {
        guard text.count > maxFull else { return text }
        let head = String(text.prefix(edge))
        let tail = String(text.suffix(edge))
        return "\(head) ...[略]... \(tail)"
    }

    private static func assembleCorrectionNotes(
        mergeNotes: String,
        stage1Stats: Stage1ApplyStats,
        stage3Stats: Stage3ApplyStats
    ) -> String? {
        var parts: [String] = []
        let trimmedMerge = mergeNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMerge.isEmpty {
            parts.append("声纹归并：\(trimmedMerge)")
        }
        if !stage1Stats.globalHits.isEmpty {
            let top = stage1Stats.globalHits
                .sorted { $0.hits > $1.hits }
                .prefix(20)
                .map { "\($0.from)->\($0.to)(\($0.hits)次)" }
                .joined(separator: "、")
            parts.append("术语全局纠偏（共命中 \(stage1Stats.totalGlobalHits) 处）：\(top)")
        }
        parts.append("局部编辑与轮次规整：段内修正 \(stage1Stats.segApplied) 处（跳过 \(stage1Stats.segSkipped) 处），轮次改派 \(stage3Stats.reassignApplied) 处，删除纯杂音附和 \(stage3Stats.dropApplied) 处，显式合并 \(stage3Stats.mergeApplied) 组。")
        return parts.joined(separator: "\n").nilIfEmpty
    }

    static func buildUnifiedDisplaySpeakerMap(
        profiles: [SpeakerProfile],
        knownCompactIDs: Set<String>
    ) -> [String: String] {
        var idsByName: [String: [String]] = [:]
        var nameByID: [String: String] = [:]

        for profile in profiles {
            let id = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            let name = profile.inferredName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty && name != id {
                nameByID[id] = name
                idsByName[name, default: []].append(id)
            }
        }

        var map: [String: String] = [:]
        for id in knownCompactIDs {
            map[id] = id
        }
        for (id, name) in nameByID {
            let groupedIDs = (idsByName[name] ?? [id])
                .uniqued()
                .sorted(by: TranscriptCompressor.compactSpeakerSort)
            let suffix = groupedIDs.joined(separator: "/")
            map[id] = "\(name)（\(suffix)）"
        }
        return map
    }

    private static func formatSpeakerOverview(
        profiles: [SpeakerProfile],
        knownCompactIDs: Set<String>,
        displaySpeakerMap: [String: String]
    ) -> String {
        var seen = Set<String>()
        var lines: [String] = []
        for profile in profiles {
            let label = displaySpeakerMap[profile.id] ?? profile.id
            if seen.insert(label).inserted {
                let role = profile.roleDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(role.isEmpty ? "- \(label)" : "- \(label)：\(role)")
            }
        }
        for id in knownCompactIDs.sorted(by: TranscriptCompressor.compactSpeakerSort) {
            let label = displaySpeakerMap[id] ?? id
            if seen.insert(label).inserted {
                lines.append("- \(label)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func joinChineseSentences(_ lhs: String, _ rhs: String) -> String {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        return "\(a)\(b)"
    }

    private static func formatTranscriptForSummary(_ segments: [SpeakerSegment]) -> String {
        segments.map { seg in
            let start = TranscriptCompressor.formatCompactTimestamp(seg.start)
            let end = TranscriptCompressor.formatCompactTimestamp(seg.end)
            let range = end == start ? start : "\(start) - \(end)"
            return "[\(range)] \(seg.speaker)：\(seg.text)"
        }.joined(separator: "\n")
    }

    private static func decodeMeta(_ jsonString: String) -> SummaryMetaResponse? {
        guard !jsonString.isEmpty, let data = jsonString.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SummaryMetaResponse.self, from: data)
    }

    private static func splitByLines(_ text: String, maxCharacters: Int) -> [String] {
        guard text.count > maxCharacters else { return [text] }
        var chunks: [String] = []
        var buffer = ""
        for line in text.components(separatedBy: "\n") {
            if !buffer.isEmpty && (buffer.count + line.count + 1) > maxCharacters {
                chunks.append(buffer)
                buffer = line
            } else {
                buffer = buffer.isEmpty ? line : "\(buffer)\n\(line)"
            }
        }
        if !buffer.isEmpty { chunks.append(buffer) }
        return chunks
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%02d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private static func fallbackTitle(context: RecordingContext) -> String {
        if let title = context.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "录音纪要 \(formatter.string(from: context.recordedAt))"
    }
}

// MARK: - Internal Working & DTO Types

private struct IndexedSegment: Sendable {
    let id: Int
    var start: Double
    var end: Double
    var originalSpeaker: String
    var canonicalGroup: String
    var displaySpeaker: String
    var text: String
    var dropped: Bool = false
}

private struct TurnSegment: Sendable {
    let id: Int
    var start: Double
    var end: Double
    var canonicalGroup: String
    var sourceSegmentIds: [Int]
    var text: String
    var dropped: Bool = false
}

private struct Stage1GlobalReplacement: Decodable, Sendable {
    let from: String
    let to: String
    let reason: String
}

private struct Stage1SegmentEdit: Decodable, Sendable {
    let segId: Int
    let op: String
    let target: String
    let replacement: String
}

private struct Stage1ChunkResponse: Decodable, Sendable {
    let globalReplacements: [Stage1GlobalReplacement]
    let segmentEdits: [Stage1SegmentEdit]
}

private struct Stage1ApplyStats: Sendable {
    let segApplied: Int
    let segSkipped: Int
    let segDropped: Int
    let totalGlobalHits: Int
    let globalHits: [(from: String, to: String, hits: Int)]
}

private struct Stage2SpeakerMapping: Decodable, Sendable {
    let speakerId: String
    let canonicalGroup: String
    let inferredName: String
    let roleDescription: String
}

private struct Stage2SpeakerRolesResponse: Decodable, Sendable {
    let speakerMappings: [Stage2SpeakerMapping]
    let mergeNotes: String
}

private struct Stage2AppliedMappings: Sendable {
    let speakerProfiles: [SpeakerProfile]
    let groupCanonicalName: [String: String]
    let groupMemberIds: [String: [String]]
    let groupDisplayName: [String: String]
    let displaySpeakerMap: [String: String]
}

private struct Stage3ReassignRule: Decodable, Sendable {
    let turnIds: [Int]
    let toGroup: String
    let reason: String
}

private struct Stage3DropRule: Decodable, Sendable {
    let turnIds: [Int]
    let reason: String
}

private struct Stage3MergeRule: Decodable, Sendable {
    let turnIds: [Int]
    let reason: String
}

private struct Stage3MergeRulesResponse: Decodable, Sendable {
    let reassign: [Stage3ReassignRule]
    let drop: [Stage3DropRule]
    let merge: [Stage3MergeRule]
}

private struct Stage3ApplyStats: Sendable {
    let dropApplied: Int
    let reassignApplied: Int
    let mergeApplied: Int
    let skipped: Int
}

private struct SummaryMetaResponse: Decodable, Sendable {
    struct ExtractedActionItem: Decodable, Sendable {
        let description: String
        let owner: String?
        let due: String?
    }

    let category: RecordingCategory
    let title: String
    let keyTopics: [String]
    let summary: String
    let actionItems: [ExtractedActionItem]
    let decisions: [String]
}

private struct SynthesizedSummaryOutput: Sendable {
    let category: RecordingCategory
    let title: String
    let summary: String
    let actionItems: [SummaryMetaResponse.ExtractedActionItem]
    let decisions: [String]
    let keyTopics: [String]
    let discussionMarkdown: String?
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
