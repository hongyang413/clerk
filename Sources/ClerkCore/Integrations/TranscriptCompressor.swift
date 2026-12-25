import Foundation

public struct CompressedSegment: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let speaker: String
    public let text: String

    public init(start: Double, end: Double, speaker: String, text: String) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
    }
}

public struct CompressedTranscript: Sendable, Equatable {
    public let segments: [CompressedSegment]
    /// Mapping from original speaker ID (e.g. `SPEAKER_00`) to compact ID (e.g. `S0`).
    public let speakerMap: [String: String]
    /// Reverse mapping from compact ID (e.g. `S0`) to original speaker ID (e.g. `SPEAKER_00`).
    public let reverseSpeakerMap: [String: String]
    /// Cumulative speaking duration in seconds keyed by compact speaker ID (`S0`, ...).
    public let speakerDurations: [String: Double]
    public let originalSegmentCount: Int
    public let originalCharCount: Int
    public let compressedCharCount: Int

    public init(
        segments: [CompressedSegment],
        speakerMap: [String: String],
        reverseSpeakerMap: [String: String],
        speakerDurations: [String: Double],
        originalSegmentCount: Int,
        originalCharCount: Int,
        compressedCharCount: Int
    ) {
        self.segments = segments
        self.speakerMap = speakerMap
        self.reverseSpeakerMap = reverseSpeakerMap
        self.speakerDurations = speakerDurations
        self.originalSegmentCount = originalSegmentCount
        self.originalCharCount = originalCharCount
        self.compressedCharCount = compressedCharCount
    }

    public func formatCompactText() -> String {
        segments.map { TranscriptCompressor.formatCompactLine($0) }.joined(separator: "\n")
    }

    public func formatDebugLog() -> String {
        let compactText = formatCompactText()
        let formattedChars = compactText.count
        let savedRatio: String
        if originalCharCount > 0 {
            let pct = Double(originalCharCount - compressedCharCount) / Double(originalCharCount) * 100.0
            savedRatio = String(format: "%.1f%%", pct)
        } else {
            savedRatio = "0.0%"
        }

        var lines: [String] = [
            "=== 04 LLM 输入清洗与压缩日志 ===",
            "原始分段数: \(originalSegmentCount)",
            "压缩后分段数: \(segments.count)",
            "原始纯文本字符数: \(originalCharCount)",
            "清洗后纯文本字符数: \(compressedCharCount) (精简 \(savedRatio))",
            "紧凑格式总字符数: \(formattedChars)",
            "",
            "--- 说话人短编号映射 ---",
        ]
        for compactID in reverseSpeakerMap.keys.sorted(by: TranscriptCompressor.compactSpeakerSort) {
            let originalID = reverseSpeakerMap[compactID] ?? compactID
            let sec = speakerDurations[compactID] ?? 0
            lines.append("\(compactID) <- \(originalID) (累计发言 \(String(format: "%.1f", sec))s)")
        }
        lines.append("")
        lines.append("--- 紧凑文本 ---")
        lines.append(compactText)
        return lines.joined(separator: "\n")
    }
}

public enum TranscriptCompressor {
    private static let isolatedFillers: Set<String> = [
        "嗯", "啊", "呃", "哦", "噢", "哎", "唉", "额", "唔", "呐",
    ]

    private static let stripPunctuationSet = CharacterSet.punctuationCharacters
        .union(.symbols)
        .union(.whitespacesAndNewlines)

    public static func compress(
        _ rawSegments: [SpeakerSegment],
        maxMergeGapSeconds: Double = 3.0,
        maxMergedCharacters: Int = 1500
    ) -> CompressedTranscript {
        let originalSegmentCount = rawSegments.count
        let originalCharCount = rawSegments.reduce(0) { $0 + $1.text.count }

        // 1. Trim & drop empty segments
        var working: [SpeakerSegment] = rawSegments.compactMap { seg in
            let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let speaker = seg.speaker.trimmingCharacters(in: .whitespacesAndNewlines)
            return SpeakerSegment(
                start: seg.start,
                end: max(seg.start, seg.end),
                speaker: speaker.isEmpty ? "SPEAKER_00" : speaker,
                text: text
            )
        }

        // 2. Drop isolated single-filler segments before merging/absorbing interruptions
        working = working.filter { seg in
            let duration = max(0, seg.end - seg.start)
            if duration <= 0.8 {
                let core = stripForFillerCheck(seg.text)
                if isolatedFillers.contains(core) {
                    return false
                }
            }
            return true
        }

        // 3. Merge adjacent same-speaker segments (sandwich jitter smoothing happens once in AlignmentStrategies)
        working = mergeAdjacent(working, maxGapSeconds: maxMergeGapSeconds, maxCharacters: maxMergedCharacters)

        // 4. Lightly collapse ASR stutters
        working = working.map { seg in
            SpeakerSegment(
                start: seg.start,
                end: seg.end,
                speaker: seg.speaker,
                text: collapseStutters(in: seg.text)
            )
        }

        // 5. Build deterministic compact speaker IDs S0..SN
        let uniqueSpeakers = Array(Set(working.map(\.speaker))).sorted()
        var speakerMap: [String: String] = [:]
        var reverseSpeakerMap: [String: String] = [:]
        for (idx, original) in uniqueSpeakers.enumerated() {
            let compact = "S\(idx)"
            speakerMap[original] = compact
            reverseSpeakerMap[compact] = original
        }

        var durations: [String: Double] = [:]
        let compressedSegments = working.map { seg -> CompressedSegment in
            let compact = speakerMap[seg.speaker] ?? "S0"
            durations[compact, default: 0] += max(0, seg.end - seg.start)
            return CompressedSegment(
                start: seg.start,
                end: seg.end,
                speaker: compact,
                text: seg.text
            )
        }

        let compressedCharCount = compressedSegments.reduce(0) { $0 + $1.text.count }
        return CompressedTranscript(
            segments: compressedSegments,
            speakerMap: speakerMap,
            reverseSpeakerMap: reverseSpeakerMap,
            speakerDurations: durations,
            originalSegmentCount: originalSegmentCount,
            originalCharCount: originalCharCount,
            compressedCharCount: compressedCharCount
        )
    }

    public static func formatCompactLine(_ segment: CompressedSegment) -> String {
        "[\(formatCompactTimestamp(segment.start))]\(segment.speaker):\(segment.text)"
    }

    public static func formatCompactTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func chunkSegments(
        _ segments: [CompressedSegment],
        maxCharacters: Int
    ) -> [[CompressedSegment]] {
        guard !segments.isEmpty else { return [] }
        let limit = max(1, maxCharacters)
        var chunks: [[CompressedSegment]] = []
        var currentChunk: [CompressedSegment] = []
        var currentChars = 0

        for segment in segments {
            let lineLen = formatCompactLine(segment).count + 1
            if !currentChunk.isEmpty && currentChars + lineLen > limit {
                chunks.append(currentChunk)
                currentChunk = [segment]
                currentChars = lineLen
            } else {
                currentChunk.append(segment)
                currentChars += lineLen
            }
        }
        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }
        return chunks
    }

    static func compactSpeakerSort(_ lhs: String, _ rhs: String) -> Bool {
        let li = Int(lhs.dropFirst()) ?? Int.max
        let ri = Int(rhs.dropFirst()) ?? Int.max
        if lhs.hasPrefix("S"), rhs.hasPrefix("S"), li != ri {
            return li < ri
        }
        return lhs < rhs
    }

    static func collapseStutters(in text: String) -> String {
        var result = collapseRepeatedSingleCJK(in: text)
        result = collapseRepeatedTwoCharCJK(in: result)
        return result
    }

    private static func collapseRepeatedSingleCJK(in text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 3 else { return text }
        var out: [UnicodeScalar] = []
        out.reserveCapacity(scalars.count)

        var i = 0
        while i < scalars.count {
            let sc = scalars[i]
            if isCJKUnified(sc) {
                var j = i + 1
                while j < scalars.count && scalars[j] == sc {
                    j += 1
                }
                let runLength = j - i
                if runLength >= 3 {
                    out.append(sc)
                } else {
                    for k in i ..< j {
                        out.append(scalars[k])
                    }
                }
                i = j
            } else {
                out.append(sc)
                i += 1
            }
        }
        return String(String.UnicodeScalarView(out))
    }

    private static func collapseRepeatedTwoCharCJK(in text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard scalars.count >= 6 else { return text }
        var out: [UnicodeScalar] = []
        out.reserveCapacity(scalars.count)

        var i = 0
        while i < scalars.count {
            if i + 5 < scalars.count,
               isCJKUnified(scalars[i]),
               isCJKUnified(scalars[i + 1]) {
                let a = scalars[i]
                let b = scalars[i + 1]
                var count = 1
                var pos = i + 2
                while pos + 1 < scalars.count && scalars[pos] == a && scalars[pos + 1] == b {
                    count += 1
                    pos += 2
                }
                if count >= 3 {
                    out.append(a)
                    out.append(b)
                    i = pos
                    continue
                }
            }
            out.append(scalars[i])
            i += 1
        }
        return String(String.UnicodeScalarView(out))
    }

    private static func isCJKUnified(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00 ... 0x9FFF, 0x3400 ... 0x4DBF:
            return true
        default:
            return false
        }
    }

    private static func stripForFillerCheck(_ text: String) -> String {
        String(text.unicodeScalars.filter { !stripPunctuationSet.contains($0) })
    }

    private static func mergeAdjacent(
        _ segments: [SpeakerSegment],
        maxGapSeconds: Double,
        maxCharacters: Int
    ) -> [SpeakerSegment] {
        var merged: [SpeakerSegment] = []
        for seg in segments {
            if let last = merged.last,
               last.speaker == seg.speaker,
               seg.start - last.end <= maxGapSeconds,
               last.text.count + seg.text.count <= maxCharacters {
                let joined = shouldInsertSpace(between: last.text, and: seg.text)
                    ? "\(last.text) \(seg.text)"
                    : "\(last.text)\(seg.text)"
                merged[merged.count - 1] = SpeakerSegment(
                    start: last.start,
                    end: max(last.end, seg.end),
                    speaker: last.speaker,
                    text: joined
                )
            } else {
                merged.append(seg)
            }
        }
        return merged
    }

    private static func shouldInsertSpace(between lhs: String, and rhs: String) -> Bool {
        guard let lastScalar = lhs.unicodeScalars.last,
              let firstScalar = rhs.unicodeScalars.first else {
            return false
        }
        if isCJKOrPunct(lastScalar) || isCJKOrPunct(firstScalar) {
            return false
        }
        if CharacterSet.punctuationCharacters.contains(firstScalar) {
            return false
        }
        return true
    }

    private static func isCJKOrPunct(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00 ... 0x9FFF,
             0x3400 ... 0x4DBF,
             0x20000 ... 0x2A6DF,
             0x3000 ... 0x303F,
             0xFF00 ... 0xFFEF:
            return true
        default:
            return false
        }
    }
}
