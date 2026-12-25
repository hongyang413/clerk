import ClerkCore
import ClerkWorkerKit
import Foundation
import Testing

@Suite("AlignmentStrategies & DiarizationGuard")
struct AlignmentStrategiesTests {
    @Test("TimestampOverlapStrategy aligns word-level timestamps to speakers")
    func wordLevelAlignment() {
        let words = [
            WordTimestamp(word: "Hello", start: 0.0, end: 0.4),
            WordTimestamp(word: "team", start: 0.5, end: 0.9),
            WordTimestamp(word: "Hi", start: 1.1, end: 1.4),
            WordTimestamp(word: "there", start: 1.5, end: 1.9),
        ]
        let transcript = TranscriptResult(
            language: "en",
            duration: 2.0,
            segments: [TranscriptSegment(start: 0.0, end: 1.9, text: "Hello team Hi there", words: words)]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 1.0, speakerID: "A"),
            SpeakerTurn(start: 1.0, end: 2.0, speakerID: "B"),
        ]

        let strategy = TimestampOverlapStrategy()
        let aligned = strategy.align(transcript: transcript, turns: turns, audioName: "meeting.wav")

        #expect(aligned.audio == "meeting.wav")
        #expect(aligned.segments.count == 2)
        #expect(aligned.segments[0].speaker == "A")
        #expect(aligned.segments[0].text == "Hello team")
        #expect(aligned.segments[1].speaker == "B")
        #expect(aligned.segments[1].text == "Hi there")
    }

    @Test("TimestampOverlapStrategy aligns segment-level without word timestamps")
    func segmentLevelAlignment() {
        let transcript = TranscriptResult(
            language: "zh",
            duration: 10.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 4.0, text: "大家好", words: nil),
                TranscriptSegment(start: 4.2, end: 9.0, text: "今天讨论架构", words: nil),
            ]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 4.1, speakerID: "A"),
            SpeakerTurn(start: 4.1, end: 9.5, speakerID: "B"),
        ]

        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "test.wav")
        #expect(aligned.segments.count == 2)
        #expect(aligned.segments[0].speaker == "A")
        #expect(aligned.segments[1].speaker == "B")
    }

    @Test("DiarizeFirstStrategy merges adjacent same-speaker turns and aligns")
    func diarizeFirstMergeAndAlign() {
        let turns = [
            SpeakerTurn(start: 0.0, end: 2.0, speakerID: "A"),
            SpeakerTurn(start: 2.3, end: 5.0, speakerID: "A"),
            SpeakerTurn(start: 5.5, end: 8.0, speakerID: "B"),
        ]
        let merged = DiarizeFirstStrategy.mergeAdjacentTurns(turns, maxGapSeconds: 0.5)
        #expect(merged.count == 2)
        #expect(merged[0] == SpeakerTurn(start: 0.0, end: 5.0, speakerID: "A"))
        #expect(merged[1] == SpeakerTurn(start: 5.5, end: 8.0, speakerID: "B"))

        let transcript = TranscriptResult(
            language: "en",
            duration: 8.0,
            segments: [
                TranscriptSegment(start: 0.5, end: 4.5, text: "First part"),
                TranscriptSegment(start: 5.6, end: 7.8, text: "Second part"),
            ]
        )
        let aligned = DiarizeFirstStrategy().align(transcript: transcript, turns: turns, audioName: "call.wav")
        #expect(aligned.segments.count == 2)
        #expect(aligned.segments[0].speaker == "A")
        #expect(aligned.segments[1].speaker == "B")
    }

    @Test("PassthroughAlignmentStrategy assigns default speaker")
    func passthroughAlignment() {
        let transcript = TranscriptResult(
            language: "en",
            duration: 5.0,
            segments: [TranscriptSegment(start: 0.0, end: 5.0, text: "Solo note")]
        )
        let aligned = PassthroughAlignmentStrategy().align(
            transcript: transcript,
            turns: [SpeakerTurn(start: 0, end: 5, speakerID: "B")],
            audioName: "note.wav"
        )
        #expect(aligned.segments.count == 1)
        #expect(aligned.segments[0].speaker == "A")
    }

    @Test("DiarizationGuard skips recordings shorter than 15 seconds")
    func shortRecordingSkipGuard() {
        let enabledOpts = DiarizationOptions(enabled: true, minDurationSeconds: 15.0)
        #expect(!DiarizationGuard.shouldRunDiarization(durationSeconds: 14.9, options: enabledOpts))
        #expect(DiarizationGuard.shouldRunDiarization(durationSeconds: 15.0, options: enabledOpts))
        #expect(DiarizationGuard.shouldRunDiarization(durationSeconds: 45.0, options: enabledOpts))

        let disabledOpts = DiarizationOptions(enabled: false, minDurationSeconds: 15.0)
        #expect(!DiarizationGuard.shouldRunDiarization(durationSeconds: 120.0, options: disabledOpts))
    }

    @Test("SpeechToArgmaxDiarizationProvider normalizes raw speaker IDs")
    func normalizeHybridSpeakerTurns() {
        let rawTurns = [
            SpeakerTurn(start: 4.0, end: 8.0, speakerID: "2"),
            SpeakerTurn(start: 0.0, end: 3.0, speakerID: "1"),
            SpeakerTurn(start: 9.0, end: 12.0, speakerID: "2"),
        ]
        let normalized = SpeechToArgmaxDiarizationProvider.normalizeSpeakerTurns(rawTurns)
        #expect(normalized == [
            SpeakerTurn(start: 0.0, end: 3.0, speakerID: "SPEAKER_00"),
            SpeakerTurn(start: 4.0, end: 8.0, speakerID: "SPEAKER_01"),
            SpeakerTurn(start: 9.0, end: 12.0, speakerID: "SPEAKER_01"),
        ])
        #expect(SpeechToArgmaxDiarizationProvider(modelsDirectory: URL(fileURLWithPath: "/tmp")).id == "speech-swift-argmax")
    }

    @Test("TimestampOverlapStrategy merges adjacent same-speaker chunks across 30s boundaries")
    func mergesAdjacentSameSpeakerChunks() {
        let chunk1Words = [
            WordTimestamp(word: "今天", start: 28.5, end: 29.0),
            WordTimestamp(word: "讨论", start: 29.1, end: 29.7),
        ]
        let chunk2Words = [
            WordTimestamp(word: "架构", start: 30.0, end: 30.6),
            WordTimestamp(word: "方案", start: 30.7, end: 31.2),
        ]
        let transcript = TranscriptResult(
            language: "Chinese",
            duration: 32.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 30.0, text: "今天讨论", words: chunk1Words),
                TranscriptSegment(start: 30.0, end: 32.0, text: "架构方案", words: chunk2Words),
            ]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 32.0, speakerID: "SPEAKER_00"),
        ]
        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "chunked.wav")
        #expect(aligned.segments.count == 1)
        #expect(aligned.segments[0].speaker == "SPEAKER_00")
        #expect(aligned.segments[0].text == "今天讨论架构方案")
    }

    @Test("TimestampOverlapStrategy assigns zero-duration words via point containment and restores punctuation")
    func zeroDurationContainmentAndPunctuation() {
        let words = [
            WordTimestamp(word: "今天", start: 1.0, end: 1.5),
            WordTimestamp(word: "讨论", start: 2.0, end: 2.0), // zero duration inside SPEAKER_00 [0, 10]
            WordTimestamp(word: "架构", start: 2.1, end: 2.5),
            WordTimestamp(word: "方案", start: 2.6, end: 3.0),
        ]
        let transcript = TranscriptResult(
            language: "Chinese",
            duration: 10.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 10.0, text: "今天讨论，架构方案。", words: words),
            ]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 10.0, speakerID: "SPEAKER_00"),
            SpeakerTurn(start: 1.9, end: 2.1, speakerID: "SPEAKER_01"),
        ]
        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "zero.wav")
        // SPEAKER_01 is a tiny 2-char <=0.8s sandwich glitch and should be absorbed into SPEAKER_00
        #expect(aligned.segments.count == 1)
        #expect(aligned.segments[0].speaker == "SPEAKER_00")
        #expect(aligned.segments[0].text == "今天讨论，架构方案。")
    }

    @Test("TimestampOverlapStrategy clause-aware alignment preserves short reply after question")
    func clauseAwareAlignmentPreservesShortReplyAfterQuestion() {
        let words = [
            WordTimestamp(word: "这", start: 0.00, end: 0.12),
            WordTimestamp(word: "样", start: 0.12, end: 0.24),
            WordTimestamp(word: "画", start: 0.24, end: 0.36),
            WordTimestamp(word: "行", start: 0.40, end: 0.52),
            WordTimestamp(word: "不", start: 0.52, end: 0.64),
            WordTimestamp(word: "行", start: 0.64, end: 0.76),
            WordTimestamp(word: "嘛", start: 0.76, end: 0.90),
            WordTimestamp(word: "可", start: 1.00, end: 1.08),
            WordTimestamp(word: "以", start: 1.08, end: 1.16),
            WordTimestamp(word: "啊", start: 1.16, end: 1.40),
            WordTimestamp(word: "那", start: 1.50, end: 1.65),
            WordTimestamp(word: "这", start: 1.65, end: 1.80),
            WordTimestamp(word: "不", start: 1.80, end: 1.95),
            WordTimestamp(word: "要", start: 1.95, end: 2.10),
            WordTimestamp(word: "再", start: 2.10, end: 2.25),
            WordTimestamp(word: "扯", start: 2.25, end: 2.40),
            WordTimestamp(word: "了", start: 2.40, end: 2.55),
        ]
        let transcript = TranscriptResult(
            language: "Chinese",
            duration: 3.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 2.6, text: "这样画，行不行嘛？可以啊。那这不要再扯了。", words: words),
            ]
        )
        // SPEAKER_01 starts 69ms late after "可" begins at 1.00
        let turns = [
            SpeakerTurn(start: 0.0, end: 1.069, speakerID: "SPEAKER_04"),
            SpeakerTurn(start: 1.069, end: 1.42, speakerID: "SPEAKER_01"),
            SpeakerTurn(start: 1.42, end: 3.0, speakerID: "SPEAKER_04"),
        ]
        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "reply.wav")
        #expect(aligned.segments.count == 3)
        #expect(aligned.segments[0].speaker == "SPEAKER_04")
        #expect(aligned.segments[0].text == "这样画，行不行嘛？")
        #expect(aligned.segments[1].speaker == "SPEAKER_01")
        #expect(aligned.segments[1].text == "可以啊。")
        #expect(aligned.segments[2].speaker == "SPEAKER_04")
        #expect(aligned.segments[2].text == "那这不要再扯了。")
    }

    @Test("TimestampOverlapStrategy prefers shorter localized turn on overlapping ties")
    func overlappingTurnsPreferShorterLocalizedInterjection() {
        let words = [
            WordTimestamp(word: "前", start: 0.0, end: 0.5),
            WordTimestamp(word: "面", start: 0.5, end: 1.0),
            WordTimestamp(word: "对", start: 10.0, end: 10.3),
            WordTimestamp(word: "对", start: 10.3, end: 10.6),
            WordTimestamp(word: "对", start: 10.6, end: 11.0),
            WordTimestamp(word: "后", start: 15.0, end: 15.5),
            WordTimestamp(word: "面", start: 15.5, end: 16.0),
        ]
        let transcript = TranscriptResult(
            language: "Chinese",
            duration: 20.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 16.0, text: "前面。对对对。后面。", words: words),
            ]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 20.0, speakerID: "SPEAKER_00"),
            SpeakerTurn(start: 9.8, end: 11.2, speakerID: "SPEAKER_01"),
        ]
        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "overlap.wav")
        #expect(aligned.segments.count == 3)
        #expect(aligned.segments[0].speaker == "SPEAKER_00")
        #expect(aligned.segments[0].text == "前面。")
        #expect(aligned.segments[1].speaker == "SPEAKER_01")
        #expect(aligned.segments[1].text == "对对对。")
        #expect(aligned.segments[2].speaker == "SPEAKER_00")
        #expect(aligned.segments[2].text == "后面。")
    }

    @Test("TimestampOverlapStrategy absorbs mid-sentence 1-char glitch only")
    func safeSmoothingAbsorbsMidSentenceGlitchOnly() {
        let words = [
            WordTimestamp(word: "我", start: 0.0, end: 0.4),
            WordTimestamp(word: "们", start: 0.4, end: 0.8),
            WordTimestamp(word: "先", start: 0.8, end: 1.2),
            WordTimestamp(word: "把", start: 1.2, end: 1.6),
            WordTimestamp(word: "这", start: 1.6, end: 2.0),
            WordTimestamp(word: "个", start: 2.0, end: 2.4),
            WordTimestamp(word: "问", start: 2.4, end: 2.8),
            WordTimestamp(word: "题", start: 2.8, end: 3.2),
            WordTimestamp(word: "讨", start: 3.2, end: 3.3),
            WordTimestamp(word: "论", start: 3.3, end: 3.7),
            WordTimestamp(word: "完", start: 3.7, end: 4.1),
            WordTimestamp(word: "再", start: 4.1, end: 4.5),
            WordTimestamp(word: "说", start: 4.5, end: 4.9),
        ]
        let transcript = TranscriptResult(
            language: "Chinese",
            duration: 6.0,
            segments: [
                TranscriptSegment(start: 0.0, end: 5.0, text: "我们先把这个问题讨论完再说", words: words),
            ]
        )
        let turns = [
            SpeakerTurn(start: 0.0, end: 3.2, speakerID: "SPEAKER_00"),
            SpeakerTurn(start: 3.2, end: 3.3, speakerID: "SPEAKER_01"),
            SpeakerTurn(start: 3.3, end: 6.0, speakerID: "SPEAKER_00"),
        ]
        let aligned = TimestampOverlapStrategy().align(transcript: transcript, turns: turns, audioName: "glitch.wav")
        #expect(aligned.segments.count == 1)
        #expect(aligned.segments[0].speaker == "SPEAKER_00")
        #expect(aligned.segments[0].text == "我们先把这个问题讨论完再说")
    }
}
