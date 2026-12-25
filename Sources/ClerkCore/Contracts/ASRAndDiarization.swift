import Foundation

public struct ModelFileArtifact: Codable, Sendable, Equatable {
    public let relativePath: String
    public let downloadURL: URL
    public let expectedSHA256: String?
    public let expectedSizeBytes: Int64?

    public init(
        relativePath: String,
        downloadURL: URL,
        expectedSHA256: String? = nil,
        expectedSizeBytes: Int64? = nil
    ) {
        self.relativePath = relativePath
        self.downloadURL = downloadURL
        self.expectedSHA256 = expectedSHA256
        self.expectedSizeBytes = expectedSizeBytes
    }
}

public struct ModelArtifactSpec: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let downloadURL: URL
    public let expectedSHA256: String?
    public let expectedSizeBytes: Int64?
    public let files: [ModelFileArtifact]?

    public init(
        id: String,
        name: String,
        downloadURL: URL,
        expectedSHA256: String? = nil,
        expectedSizeBytes: Int64? = nil,
        files: [ModelFileArtifact]? = nil
    ) {
        self.id = id
        self.name = name
        self.downloadURL = downloadURL
        self.expectedSHA256 = expectedSHA256
        self.expectedSizeBytes = expectedSizeBytes
        self.files = files
    }
}

public struct ASRCapabilities: Codable, Sendable, Equatable {
    public let supportsWordTimestamps: Bool
    public let supportsSegmentTimestamps: Bool
    public let includesDiarization: Bool
    public let modelSpecs: [ModelArtifactSpec]

    public init(
        supportsWordTimestamps: Bool,
        supportsSegmentTimestamps: Bool,
        includesDiarization: Bool,
        modelSpecs: [ModelArtifactSpec] = []
    ) {
        self.supportsWordTimestamps = supportsWordTimestamps
        self.supportsSegmentTimestamps = supportsSegmentTimestamps
        self.includesDiarization = includesDiarization
        self.modelSpecs = modelSpecs
    }
}

public struct ASROptions: Codable, Sendable, Equatable {
    public let provider: String
    public let model: String
    public let language: String
    public let enableForcedAligner: Bool

    public init(
        provider: String = "mlx-qwen3-asr",
        model: String = "qwen3-asr-1.7b-8bit",
        language: String = "auto",
        enableForcedAligner: Bool = true
    ) {
        self.provider = provider
        self.model = model
        self.language = language
        self.enableForcedAligner = enableForcedAligner
    }
}

public struct WordTimestamp: Codable, Sendable, Equatable {
    public let word: String
    public let start: Double
    public let end: Double

    public init(word: String, start: Double, end: Double) {
        self.word = word
        self.start = start
        self.end = end
    }
}

public struct TranscriptSegment: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String
    public let words: [WordTimestamp]?

    public init(start: Double, end: Double, text: String, words: [WordTimestamp]? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.words = words
    }
}

public struct TranscriptResult: Codable, Sendable, Equatable {
    public let language: String
    public let duration: Double
    public let segments: [TranscriptSegment]

    public init(language: String, duration: Double, segments: [TranscriptSegment]) {
        self.language = language
        self.duration = duration
        self.segments = segments
    }
}

public protocol ASRProvider: Sendable {
    var id: String { get }
    var capabilities: ASRCapabilities { get }
    func load() async throws
    func unload() async
    func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult
}

public struct DiarizationOptions: Codable, Sendable, Equatable {
    public let provider: String
    public let enabled: Bool
    public let minDurationSeconds: Double
    public let minSpeakers: Int?
    public let maxSpeakers: Int?

    public init(
        provider: String = "speech-swift-argmax",
        enabled: Bool = true,
        minDurationSeconds: Double = 15.0,
        minSpeakers: Int? = nil,
        maxSpeakers: Int? = nil
    ) {
        self.provider = provider
        self.enabled = enabled
        self.minDurationSeconds = minDurationSeconds
        self.minSpeakers = minSpeakers
        self.maxSpeakers = maxSpeakers
    }
}

public struct SpeakerTurn: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let speakerID: String

    public init(start: Double, end: Double, speakerID: String) {
        self.start = start
        self.end = end
        self.speakerID = speakerID
    }
}

public protocol DiarizationProvider: Sendable {
    var id: String { get }
    func load() async throws
    func unload() async
    func diarize(wavURL: URL, options: DiarizationOptions) async throws -> [SpeakerTurn]
}

public struct SpeakerSegment: Codable, Sendable, Equatable {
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

public struct AlignedTranscript: Codable, Sendable, Equatable {
    public let audio: String
    public let duration: Double
    public let language: String
    public let segments: [SpeakerSegment]

    public init(audio: String, duration: Double, language: String, segments: [SpeakerSegment]) {
        self.audio = audio
        self.duration = duration
        self.language = language
        self.segments = segments
    }
}

public protocol AlignmentStrategy: Sendable {
    var id: String { get }
    func align(
        transcript: TranscriptResult,
        turns: [SpeakerTurn],
        audioName: String
    ) -> AlignedTranscript
}
