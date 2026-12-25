import Foundation

public struct PassthroughPostProcessor: PostProcessor, Sendable {
    public let id = "passthrough"

    public init() {}

    public func process(
        transcript: AlignedTranscript,
        context: RecordingContext
    ) async throws -> MeetingArtifact {
        let title: String
        if let sourceTitle = context.sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sourceTitle.isEmpty {
            title = sourceTitle
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            title = "本地转写 \(formatter.string(from: context.recordedAt))"
        }

        let distinctSpeakers = Set(transcript.segments.map(\.speaker)).count
        let category: RecordingCategory = distinctSpeakers > 1 ? .meeting : .personalNote

        let summary: String
        if transcript.segments.isEmpty {
            summary = "仅本地转写模式（无有效语音内容）。"
        } else {
            let preview = transcript.segments.prefix(3).map(\.text).joined(separator: " ")
            let clipped = String(preview.prefix(200))
            summary = "仅本地转写模式（未调用远端 AI）。内容节选：\(clipped)"
        }

        return MeetingArtifact(
            recordingID: context.recordingID,
            title: title,
            sourceTitle: context.sourceTitle,
            category: category,
            recordedAt: context.recordedAt,
            duration: context.duration,
            summary: summary,
            actionItems: [],
            decisions: [],
            keyTopics: [],
            cleanedTranscript: transcript.segments,
            rawTranscript: transcript.segments,
            hasAISummary: false
        )
    }
}
