import ClerkCore
import Foundation

public enum DiarizationGuard {
    public static func shouldRunDiarization(durationSeconds: Double, options: DiarizationOptions) -> Bool {
        guard options.enabled else { return false }
        return durationSeconds >= options.minDurationSeconds
    }

    public static func wavDurationSeconds(url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 4096), header.count >= 44 else {
            return nil
        }
        guard String(data: header[0..<4], encoding: .ascii) == "RIFF",
              String(data: header[8..<12], encoding: .ascii) == "WAVE" else {
            return nil
        }

        var offset = 12
        var byteRate: UInt32 = 0
        var dataSize: UInt32 = 0

        while offset + 8 <= header.count {
            let chunkID = String(data: header[offset..<(offset + 4)], encoding: .ascii)
            let chunkSize = header.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                $0.load(as: UInt32.self).littleEndian
            }
            if chunkID == "fmt " && offset + 8 + 12 <= header.count {
                byteRate = header.subdata(in: (offset + 16)..<(offset + 20)).withUnsafeBytes {
                    $0.load(as: UInt32.self).littleEndian
                }
            } else if chunkID == "data" {
                dataSize = chunkSize
                break
            }
            offset += 8 + Int(chunkSize) + (Int(chunkSize) % 2)
        }

        guard byteRate > 0, dataSize > 0 else { return nil }
        return Double(dataSize) / Double(byteRate)
    }
}

public struct TimestampOverlapStrategy: AlignmentStrategy, Sendable {
    public let id: String = "timestamp_overlap"
    public let defaultSpeaker: String

    public init(defaultSpeaker: String = "A") {
        self.defaultSpeaker = defaultSpeaker
    }

    public func align(
        transcript: TranscriptResult,
        turns: [SpeakerTurn],
        audioName: String
    ) -> AlignedTranscript {
        guard !turns.isEmpty else {
            let segments = transcript.segments.map {
                SpeakerSegment(start: $0.start, end: $0.end, speaker: defaultSpeaker, text: $0.text)
            }
            return AlignedTranscript(
                audio: audioName,
                duration: transcript.duration,
                language: transcript.language,
                segments: segments
            )
        }

        var alignedSegments: [SpeakerSegment] = []

        for segment in transcript.segments {
            if let rawWords = segment.words, !rawWords.isEmpty {
                let words = AlignmentHelpers.restorePunctuation(words: rawWords, referenceText: segment.text)
                let clauses = AlignmentHelpers.splitIntoClauses(words, pauseThreshold: 0.35)

                for clause in clauses {
                    guard !clause.isEmpty else { continue }
                    let coreLength = clause.reduce(0) { $0 + AlignmentHelpers.stripPunctuation($1.word).count }
                    let endsWithClausePunct = clause.last.map { AlignmentHelpers.endsWithClausePunctuation($0.word) } ?? false
                    let clauseVote = AlignmentHelpers.bestSpeakerForClause(
                        words: clause,
                        turns: turns,
                        fallback: defaultSpeaker
                    )

                    if coreLength <= 12 && (endsWithClausePunct || clauseVote.dominantShare >= 0.65) {
                        alignedSegments.append(
                            SpeakerSegment(
                                start: clause.first!.start,
                                end: clause.last!.end,
                                speaker: clauseVote.speaker,
                                text: AlignmentHelpers.joinWords(clause.map(\.word))
                            )
                        )
                    } else {
                        var assigned: [(word: WordTimestamp, speaker: String)] = clause.map { word in
                            let spk = AlignmentHelpers.bestSpeaker(
                                start: word.start,
                                end: word.end,
                                turns: turns,
                                fallback: defaultSpeaker,
                                preferShorterOnTie: true
                            )
                            return (word, spk)
                        }

                        // Snap a single stray character right after clause/comma punctuation to the following speaker
                        if assigned.count >= 3 {
                            for k in 1 ..< (assigned.count - 1) {
                                let prevWord = assigned[k - 1].word.word
                                let prevSpeaker = assigned[k - 1].speaker
                                let curWord = assigned[k].word.word
                                let curSpeaker = assigned[k].speaker
                                let nextSpeaker = assigned[k + 1].speaker
                                if AlignmentHelpers.endsWithBoundarySnapPunctuation(prevWord),
                                   curSpeaker == prevSpeaker,
                                   nextSpeaker != curSpeaker,
                                   AlignmentHelpers.stripPunctuation(curWord).count == 1 {
                                    assigned[k].speaker = nextSpeaker
                                }
                            }
                        }

                        var currentSpeaker: String?
                        var currentWords: [WordTimestamp] = []
                        for item in assigned {
                            if let active = currentSpeaker, active != item.speaker, !currentWords.isEmpty {
                                alignedSegments.append(
                                    SpeakerSegment(
                                        start: currentWords.first!.start,
                                        end: currentWords.last!.end,
                                        speaker: active,
                                        text: AlignmentHelpers.joinWords(currentWords.map(\.word))
                                    )
                                )
                                currentWords.removeAll(keepingCapacity: true)
                            }
                            currentSpeaker = item.speaker
                            currentWords.append(item.word)
                        }
                        if let active = currentSpeaker, !currentWords.isEmpty {
                            alignedSegments.append(
                                SpeakerSegment(
                                    start: currentWords.first!.start,
                                    end: currentWords.last!.end,
                                    speaker: active,
                                    text: AlignmentHelpers.joinWords(currentWords.map(\.word))
                                )
                            )
                        }
                    }
                }
            } else {
                let speaker = AlignmentHelpers.bestSpeaker(
                    start: segment.start,
                    end: segment.end,
                    turns: turns,
                    fallback: defaultSpeaker,
                    preferShorterOnTie: true
                )
                alignedSegments.append(
                    SpeakerSegment(
                        start: segment.start,
                        end: segment.end,
                        speaker: speaker,
                        text: segment.text
                    )
                )
            }
        }

        let merged = AlignmentHelpers.mergeAdjacentSegments(alignedSegments, maxGapSeconds: 3.0, maxCharacters: 1500)
        let smoothed = AlignmentHelpers.absorbShortInterruptions(merged)
        return AlignedTranscript(
            audio: audioName,
            duration: transcript.duration,
            language: transcript.language,
            segments: smoothed
        )
    }
}

public struct DiarizeFirstStrategy: AlignmentStrategy, Sendable {
    public let id: String = "diarize_first"
    public let defaultSpeaker: String
    public let maxMergeGapSeconds: Double

    public init(defaultSpeaker: String = "A", maxMergeGapSeconds: Double = 0.5) {
        self.defaultSpeaker = defaultSpeaker
        self.maxMergeGapSeconds = maxMergeGapSeconds
    }

    public static func mergeAdjacentTurns(
        _ turns: [SpeakerTurn],
        maxGapSeconds: Double = 0.5
    ) -> [SpeakerTurn] {
        let sorted = turns.sorted { $0.start < $1.start }
        var merged: [SpeakerTurn] = []
        for turn in sorted {
            if let last = merged.last,
               last.speakerID == turn.speakerID,
               turn.start - last.end <= maxGapSeconds {
                merged[merged.count - 1] = SpeakerTurn(
                    start: last.start,
                    end: max(last.end, turn.end),
                    speakerID: last.speakerID
                )
            } else {
                merged.append(turn)
            }
        }
        return merged
    }

    public func align(
        transcript: TranscriptResult,
        turns: [SpeakerTurn],
        audioName: String
    ) -> AlignedTranscript {
        let mergedTurns = Self.mergeAdjacentTurns(turns, maxGapSeconds: maxMergeGapSeconds)
        guard !mergedTurns.isEmpty else {
            let segments = transcript.segments.map {
                SpeakerSegment(start: $0.start, end: $0.end, speaker: defaultSpeaker, text: $0.text)
            }
            return AlignedTranscript(
                audio: audioName,
                duration: transcript.duration,
                language: transcript.language,
                segments: segments
            )
        }

        let segments = transcript.segments.map { segment in
            let speaker = AlignmentHelpers.bestSpeaker(
                start: segment.start,
                end: segment.end,
                turns: mergedTurns,
                fallback: defaultSpeaker
            )
            return SpeakerSegment(
                start: segment.start,
                end: segment.end,
                speaker: speaker,
                text: segment.text
            )
        }

        return AlignedTranscript(
            audio: audioName,
            duration: transcript.duration,
            language: transcript.language,
            segments: segments
        )
    }
}

public struct PassthroughAlignmentStrategy: AlignmentStrategy, Sendable {
    public let id: String = "passthrough"
    public let defaultSpeaker: String

    public init(defaultSpeaker: String = "A") {
        self.defaultSpeaker = defaultSpeaker
    }

    public func align(
        transcript: TranscriptResult,
        turns: [SpeakerTurn],
        audioName: String
    ) -> AlignedTranscript {
        let segments = transcript.segments.map {
            SpeakerSegment(start: $0.start, end: $0.end, speaker: defaultSpeaker, text: $0.text)
        }
        return AlignedTranscript(
            audio: audioName,
            duration: transcript.duration,
            language: transcript.language,
            segments: segments
        )
    }
}

enum AlignmentHelpers {
    private static let openingPunct: Set<Character> = ["《", "“", "‘", "「", "『", "（", "("]
    private static let trailingPunct: Set<Character> = ["，", "。", "？", "！", "、", "；", "：", "”", "’", "》", "」", "』", "）", ",", ".", "?", "!", ";", ":", ")"]
    private static let sentenceEndPunct: Set<Character> = ["。", "？", "！", "?", "!"]
    private static let clauseSplitPunct: Set<Character> = ["。", "？", "！", "；", "?", "!", ";"]
    private static let boundarySnapPunct: Set<Character> = ["，", "。", "？", "！", "；", ",", "?", "!", ";"]
    private static let isolatedFillers: Set<String> = ["嗯", "啊", "呃", "哦", "噢", "哎", "唉", "额", "唔", "呐"]

    static func stripPunctuation(_ text: String) -> String {
        String(text.filter { !openingPunct.contains($0) && !trailingPunct.contains($0) && !$0.isWhitespace })
    }

    static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return sentenceEndPunct.contains(last)
    }

    static func endsWithClausePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return clauseSplitPunct.contains(last)
    }

    static func endsWithBoundarySnapPunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return boundarySnapPunct.contains(last)
    }

    static func splitIntoClauses(
        _ words: [WordTimestamp],
        pauseThreshold: Double = 0.35
    ) -> [[WordTimestamp]] {
        var clauses: [[WordTimestamp]] = []
        var current: [WordTimestamp] = []
        for word in words {
            if let last = current.last, (word.start - last.end) >= pauseThreshold {
                clauses.append(current)
                current.removeAll(keepingCapacity: true)
            }
            current.append(word)
            if word.word.contains(where: { clauseSplitPunct.contains($0) }) {
                clauses.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            clauses.append(current)
        }
        return clauses
    }

    static func bestSpeakerForClause(
        words: [WordTimestamp],
        turns: [SpeakerTurn],
        fallback: String,
        preferShorterOnTie: Bool = true
    ) -> (speaker: String, dominantShare: Double) {
        guard !turns.isEmpty, !words.isEmpty else {
            return (fallback, 1.0)
        }

        var totals: [String: Double] = [:]
        var turnDurations: [String: [Double]] = [:]

        for word in words {
            let ws = word.start
            let we = word.end
            if we <= ws {
                let mid = (ws + we) / 2.0
                for turn in turns where turn.start <= mid && mid <= turn.end {
                    totals[turn.speakerID, default: 0] += 0.01
                    turnDurations[turn.speakerID, default: []].append(max(0, turn.end - turn.start))
                }
            } else {
                for turn in turns {
                    let overlap = max(0, min(we, turn.end) - max(ws, turn.start))
                    if overlap > 0 {
                        totals[turn.speakerID, default: 0] += overlap
                        turnDurations[turn.speakerID, default: []].append(max(0, turn.end - turn.start))
                    }
                }
            }
        }

        if let maxOverlap = totals.values.max(), maxOverlap > 0 {
            let totalSum = totals.values.reduce(0, +)
            let tied = totals.filter { abs($0.value - maxOverlap) <= 1e-6 }.map(\.key)
            let winner: String
            if preferShorterOnTie, tied.count > 1 {
                winner = tied.min { lhs, rhs in
                    let lhsAvg = averageDuration(turnDurations[lhs])
                    let rhsAvg = averageDuration(turnDurations[rhs])
                    if abs(lhsAvg - rhsAvg) > 1e-6 {
                        return lhsAvg < rhsAvg
                    }
                    return lhs < rhs
                } ?? tied[0]
            } else {
                winner = tied.sorted()[0]
            }
            let share = totalSum > 0 ? (maxOverlap / totalSum) : 1.0
            return (winner, share)
        }

        let fallbackSpeaker = bestSpeaker(
            start: words.first!.start,
            end: words.last!.end,
            turns: turns,
            fallback: fallback,
            preferShorterOnTie: preferShorterOnTie
        )
        return (fallbackSpeaker, 1.0)
    }

    static func bestSpeaker(
        start: Double,
        end: Double,
        turns: [SpeakerTurn],
        fallback: String,
        preferShorterOnTie: Bool = true
    ) -> String {
        guard !turns.isEmpty else { return fallback }

        var totals: [String: Double] = [:]
        var turnDurations: [String: [Double]] = [:]

        for turn in turns {
            let overlap = max(0, min(end, turn.end) - max(start, turn.start))
            if overlap > 0 {
                totals[turn.speakerID, default: 0] += overlap
                turnDurations[turn.speakerID, default: []].append(max(0, turn.end - turn.start))
            }
        }

        if let maxOverlap = totals.values.max(), maxOverlap > 0 {
            let tied = totals.filter { abs($0.value - maxOverlap) <= 1e-6 }.map(\.key)
            if preferShorterOnTie, tied.count > 1 {
                return tied.min { lhs, rhs in
                    let lhsAvg = averageDuration(turnDurations[lhs])
                    let rhsAvg = averageDuration(turnDurations[rhs])
                    if abs(lhsAvg - rhsAvg) > 1e-6 {
                        return lhsAvg < rhsAvg
                    }
                    return lhs < rhs
                } ?? tied[0]
            }
            return tied.sorted()[0]
        }

        // For zero-duration words (start == end) or tiny gaps, check point containment first.
        let mid = (start + end) / 2.0
        let containing = turns.filter { $0.start <= mid && mid <= $0.end }
        if !containing.isEmpty {
            if preferShorterOnTie, containing.count > 1 {
                let shortest = containing.min { lhs, rhs in
                    let lhsDur = lhs.end - lhs.start
                    let rhsDur = rhs.end - rhs.start
                    if abs(lhsDur - rhsDur) > 1e-6 {
                        return lhsDur < rhsDur
                    }
                    let lhsDepth = min(mid - lhs.start, lhs.end - mid)
                    let rhsDepth = min(mid - rhs.start, rhs.end - mid)
                    return lhsDepth > rhsDepth
                }
                if let shortest { return shortest.speakerID }
            }
            if let deepest = containing.max(by: { lhs, rhs in
                let lhsDepth = min(mid - lhs.start, lhs.end - mid)
                let rhsDepth = min(mid - rhs.start, rhs.end - mid)
                if lhsDepth != rhsDepth {
                    return lhsDepth < rhsDepth
                }
                return (lhs.end - lhs.start) < (rhs.end - rhs.start)
            }) {
                return deepest.speakerID
            }
        }

        // Fall back to nearest turn by edge distance rather than midpoint distance.
        let nearest = turns.min { lhs, rhs in
            let lhsDist = min(abs(mid - lhs.start), abs(mid - lhs.end))
            let rhsDist = min(abs(mid - rhs.start), abs(mid - rhs.end))
            return lhsDist < rhsDist
        }
        return nearest?.speakerID ?? fallback
    }

    private static func averageDuration(_ durations: [Double]?) -> Double {
        guard let durations, !durations.isEmpty else { return .greatestFiniteMagnitude }
        return durations.reduce(0, +) / Double(durations.count)
    }

    static func absorbShortInterruptions(
        _ segments: [SpeakerSegment],
        maxCharacters: Int = 2,
        maxDurationSeconds: Double = 0.35
    ) -> [SpeakerSegment] {
        guard segments.count >= 3 else { return segments }
        var current = segments
        var changed = true
        while changed && current.count >= 3 {
            changed = false
            var next: [SpeakerSegment] = []
            var i = 0
            while i < current.count {
                if i > 0, i < current.count - 1,
                   let prev = next.last,
                   prev.speaker == current[i + 1].speaker,
                   current[i].speaker != prev.speaker {
                    let prevEndsSent = endsWithSentencePunctuation(prev.text)
                    let trimmed = current[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let curCore = stripPunctuation(trimmed)
                    let curEndsSent = endsWithSentencePunctuation(trimmed)
                    let duration = max(0, current[i].end - current[i].start)
                    let isIsolatedFiller = isolatedFillers.contains(curCore)

                    // Never swallow turns across a sentence boundary; only absorb tiny mid-sentence glitches
                    // or short isolated fillers inside an unfinished turn.
                    let shouldAbsorb = !prevEndsSent && (
                        (isIsolatedFiller && duration <= 0.8)
                        || (!curEndsSent && curCore.count <= maxCharacters && duration <= maxDurationSeconds)
                    )
                    if shouldAbsorb {
                        let joined = joinWords([prev.text, trimmed])
                        next[next.count - 1] = SpeakerSegment(
                            start: prev.start,
                            end: max(prev.end, current[i].end),
                            speaker: prev.speaker,
                            text: joined
                        )
                        changed = true
                        i += 1
                        continue
                    }
                }
                next.append(current[i])
                i += 1
            }
            current = mergeAdjacentSegments(next, maxGapSeconds: 3.0, maxCharacters: 1500)
        }
        return current
    }

    static func restorePunctuation(
        words: [WordTimestamp],
        referenceText: String
    ) -> [WordTimestamp] {
        guard !words.isEmpty else { return words }
        let ref = referenceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { return words }

        let chars = Array(ref)
        let n = chars.count
        var cursor = 0
        var result: [WordTimestamp] = []
        result.reserveCapacity(words.count)

        let openingPunct: Set<Character> = ["《", "“", "‘", "「", "『", "（", "("]
        let trailingPunct: Set<Character> = ["，", "。", "？", "！", "、", "；", "：", "”", "’", "》", "」", "』", "）", ",", ".", "?", "!", ";", ":", ")"]

        for word in words {
            let trimmedWord = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedWord.isEmpty else {
                result.append(word)
                continue
            }
            // If word already ends with punctuation, keep as is.
            let targetChars = Array(trimmedWord)
            var searchStart = cursor
            var leadingPrefix = ""

            // Collect opening punctuation right at cursor
            while searchStart < n && (chars[searchStart].isWhitespace || openingPunct.contains(chars[searchStart]) || trailingPunct.contains(chars[searchStart])) {
                if openingPunct.contains(chars[searchStart]) {
                    leadingPrefix.append(chars[searchStart])
                }
                searchStart += 1
            }

            // Try to match targetChars within a small lookahead window
            let maxLookahead = min(n, searchStart + 12)
            var matchedStart: Int?
            var matchedEnd: Int?
            let lowerTarget = targetChars.map { Character(String($0).lowercased()) }

            if !lowerTarget.isEmpty {
                var pos = searchStart
                while pos < maxLookahead {
                    var rIdx = pos
                    var tIdx = 0
                    while rIdx < n && tIdx < lowerTarget.count {
                        let rc = chars[rIdx]
                        if rc.isWhitespace || openingPunct.contains(rc) || trailingPunct.contains(rc) {
                            rIdx += 1
                            continue
                        }
                        let lowerRC = Character(String(rc).lowercased())
                        if lowerRC == lowerTarget[tIdx] {
                            rIdx += 1
                            tIdx += 1
                        } else {
                            break
                        }
                    }
                    if tIdx == lowerTarget.count {
                        matchedStart = pos
                        matchedEnd = rIdx
                        break
                    }
                    pos += 1
                }
            }

            if let ms = matchedStart, let me = matchedEnd {
                // Capture any opening punctuation between cursor and ms
                if leadingPrefix.isEmpty {
                    for k in cursor ..< ms where openingPunct.contains(chars[k]) {
                        leadingPrefix.append(chars[k])
                    }
                }
                var suffix = ""
                var after = me
                while after < n && (trailingPunct.contains(chars[after]) || chars[after].isWhitespace) {
                    if trailingPunct.contains(chars[after]) {
                        suffix.append(chars[after])
                    }
                    after += 1
                }
                let updatedWord = leadingPrefix + trimmedWord + suffix
                result.append(WordTimestamp(word: updatedWord, start: word.start, end: word.end))
                cursor = after
            } else {
                result.append(word)
            }
        }
        return result
    }

    static func mergeAdjacentSegments(
        _ segments: [SpeakerSegment],
        maxGapSeconds: Double = 1.5,
        maxCharacters: Int = 400
    ) -> [SpeakerSegment] {
        var merged: [SpeakerSegment] = []
        for segment in segments {
            let trimmedText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedText.isEmpty else { continue }
            if let last = merged.last,
               last.speaker == segment.speaker,
               segment.start - last.end <= maxGapSeconds,
               last.text.count + trimmedText.count <= maxCharacters {
                let joined = joinWords([last.text, trimmedText])
                merged[merged.count - 1] = SpeakerSegment(
                    start: last.start,
                    end: max(last.end, segment.end),
                    speaker: last.speaker,
                    text: joined
                )
            } else {
                merged.append(
                    SpeakerSegment(
                        start: segment.start,
                        end: segment.end,
                        speaker: segment.speaker,
                        text: trimmedText
                    )
                )
            }
        }
        return merged
    }

    static func joinWords(_ words: [String]) -> String {
        var result = ""
        for rawWord in words {
            let word = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            if result.isEmpty {
                result = word
            } else if shouldInsertSpace(between: result, and: word) {
                result += " " + word
            } else {
                result += word
            }
        }
        return result
    }

    private static func shouldInsertSpace(between lhs: String, and rhs: String) -> Bool {
        guard let lastScalar = lhs.unicodeScalars.last,
              let firstScalar = rhs.unicodeScalars.first else {
            return false
        }
        // Do not insert space around CJK characters or punctuation.
        if isCJK(lastScalar) || isCJK(firstScalar) {
            return false
        }
        let punctuation = CharacterSet.punctuationCharacters
        if punctuation.contains(firstScalar) {
            return false
        }
        return true
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0x20000...0x2A6DF,
             0x3000...0x303F,
             0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}
