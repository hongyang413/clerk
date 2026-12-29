import Foundation

public enum RecordingStatus: String, Codable, Sendable, CaseIterable {
    case ignoredExisting = "ignored_existing"
    case hidden = "hidden"
    case discovered
    case stabilizing
    case queued
    case decoding
    case transcribing
    case diarizing
    case aligning
    case summarizing
    case archiving
    case notifying
    case done
    case failed
    case cancelled
}

public enum RequeueMode: String, Codable, Sendable, Equatable {
    case resume
    case resummarize
    case fullFresh
    case pushOnly
}

public enum PipelineNoticeKind: Sendable, Equatable {
    case restoredPrevious
    case resummarizedLocalOnly
    case repushed
    case repushedProviders([PushProvider])
}

public enum DeliveryChannelType: String, Codable, Sendable, CaseIterable {
    case archive
    case notifier
}

public enum DeliveryStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case success
    case failed
}

public struct RecordingRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let sourceID: String
    public let sourcePath: String
    public let contentHash: String
    public var title: String?
    public var summaryTitle: String?
    public let recordedAt: Date
    public var durationSeconds: Double?
    public var status: RecordingStatus
    public var errorStage: String?
    public var errorMessage: String?
    public var attemptCount: Int
    public var transcriptJSONPath: String?
    public var artifactJSONPath: String?
    public var localMarkdownPath: String?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        sourceID: String,
        sourcePath: String,
        contentHash: String,
        title: String? = nil,
        summaryTitle: String? = nil,
        recordedAt: Date,
        durationSeconds: Double? = nil,
        status: RecordingStatus,
        errorStage: String? = nil,
        errorMessage: String? = nil,
        attemptCount: Int = 0,
        transcriptJSONPath: String? = nil,
        artifactJSONPath: String? = nil,
        localMarkdownPath: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourcePath = sourcePath
        self.contentHash = contentHash
        self.title = title
        self.summaryTitle = summaryTitle
        self.recordedAt = recordedAt
        self.durationSeconds = durationSeconds
        self.status = status
        self.errorStage = errorStage
        self.errorMessage = errorMessage
        self.attemptCount = attemptCount
        self.transcriptJSONPath = transcriptJSONPath
        self.artifactJSONPath = artifactJSONPath
        self.localMarkdownPath = localMarkdownPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct DeliveryRecord: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let recordingID: String
    public let channelType: DeliveryChannelType
    public let channelID: String
    public var status: DeliveryStatus
    public var externalID: String?
    public var externalURL: String?
    public var attemptCount: Int
    public var lastError: String?
    public var updatedAt: Date

    public init(
        id: String,
        recordingID: String,
        channelType: DeliveryChannelType,
        channelID: String,
        status: DeliveryStatus,
        externalID: String? = nil,
        externalURL: String? = nil,
        attemptCount: Int = 0,
        lastError: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.recordingID = recordingID
        self.channelType = channelType
        self.channelID = channelID
        self.status = status
        self.externalID = externalID
        self.externalURL = externalURL
        self.attemptCount = attemptCount
        self.lastError = lastError
        self.updatedAt = updatedAt
    }
}

public struct PipelineProgressSnapshot: Sendable, Equatable {
    public let recordingID: String
    public let title: String
    public let status: RecordingStatus
    public let stageProgress: Double
    public let message: String?
    public let notice: PipelineNoticeKind?
    public let failedStage: RecordingStatus?
    public let updatedAt: Date

    public init(
        recordingID: String,
        title: String,
        status: RecordingStatus,
        stageProgress: Double = 0,
        message: String? = nil,
        notice: PipelineNoticeKind? = nil,
        failedStage: RecordingStatus? = nil,
        updatedAt: Date = Date()
    ) {
        self.recordingID = recordingID
        self.title = title
        self.status = status
        self.stageProgress = stageProgress
        self.message = message
        self.notice = notice
        self.failedStage = failedStage
        self.updatedAt = updatedAt
    }
}
