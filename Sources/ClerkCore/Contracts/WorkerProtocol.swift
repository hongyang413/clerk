import Foundation

public struct WorkerASRConfig: Codable, Sendable, Equatable {
    public let provider: String
    public let model: String
    public let language: String
    public let enableForcedAligner: Bool

    enum CodingKeys: String, CodingKey {
        case provider
        case model
        case language
        case enableForcedAligner = "enable_forced_aligner"
    }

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

public struct WorkerDiarizationConfig: Codable, Sendable, Equatable {
    public let provider: String
    public let enabled: Bool
    public let minDurationSeconds: Double

    enum CodingKeys: String, CodingKey {
        case provider
        case enabled
        case minDurationSeconds = "min_duration_seconds"
    }

    public init(
        provider: String = "speech-swift-argmax",
        enabled: Bool = true,
        minDurationSeconds: Double = 15.0
    ) {
        self.provider = provider
        self.enabled = enabled
        self.minDurationSeconds = minDurationSeconds
    }
}

public struct WorkerJobRequest: Codable, Sendable, Equatable {
    public let jobID: String
    public let wavPath: String
    public let asr: WorkerASRConfig
    public let diarization: WorkerDiarizationConfig
    public let alignment: String
    public let debugOutputDirectory: String?

    enum CodingKeys: String, CodingKey {
        case jobID = "job_id"
        case wavPath = "wav_path"
        case asr
        case diarization
        case alignment
        case debugOutputDirectory = "debug_output_directory"
    }

    public init(
        jobID: String,
        wavPath: String,
        asr: WorkerASRConfig = WorkerASRConfig(),
        diarization: WorkerDiarizationConfig = WorkerDiarizationConfig(),
        alignment: String = "timestamp_overlap",
        debugOutputDirectory: String? = nil
    ) {
        self.jobID = jobID
        self.wavPath = wavPath
        self.asr = asr
        self.diarization = diarization
        self.alignment = alignment
        self.debugOutputDirectory = debugOutputDirectory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.jobID = try container.decode(String.self, forKey: .jobID)
        self.wavPath = try container.decode(String.self, forKey: .wavPath)
        self.asr = try container.decode(WorkerASRConfig.self, forKey: .asr)
        self.diarization = try container.decode(WorkerDiarizationConfig.self, forKey: .diarization)
        self.alignment = try container.decode(String.self, forKey: .alignment)
        self.debugOutputDirectory = try container.decodeIfPresent(String.self, forKey: .debugOutputDirectory)
    }
}

public enum WorkerJobStreamEvent: Codable, Sendable, Equatable {
    case progress(stage: String, progress: Double)
    case completed(result: AlignedTranscript)
    case failed(stage: String?, message: String)

    enum CodingKeys: String, CodingKey {
        case type
        case stage
        case progress
        case result
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "progress":
            let stage = try container.decode(String.self, forKey: .stage)
            let progress = try container.decode(Double.self, forKey: .progress)
            self = .progress(stage: stage, progress: progress)
        case "completed":
            let result = try container.decode(AlignedTranscript.self, forKey: .result)
            self = .completed(result: result)
        case "failed":
            let stage = try container.decodeIfPresent(String.self, forKey: .stage)
            let message = try container.decode(String.self, forKey: .message)
            self = .failed(stage: stage, message: message)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown WorkerJobStreamEvent type: \(type)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .progress(stage, progress):
            try container.encode("progress", forKey: .type)
            try container.encode(stage, forKey: .stage)
            try container.encode(progress, forKey: .progress)
        case let .completed(result):
            try container.encode("completed", forKey: .type)
            try container.encode(result, forKey: .result)
        case let .failed(stage, message):
            try container.encode("failed", forKey: .type)
            try container.encodeIfPresent(stage, forKey: .stage)
            try container.encode(message, forKey: .message)
        }
    }
}

public struct WorkerHealth: Codable, Sendable, Equatable {
    public let status: String
    public let loadedModels: [String]
    public let memoryBytes: UInt64
    public let idleSeconds: Double

    enum CodingKeys: String, CodingKey {
        case status
        case loadedModels = "loaded_models"
        case memoryBytes = "memory_bytes"
        case idleSeconds = "idle_seconds"
    }

    public init(
        status: String,
        loadedModels: [String] = [],
        memoryBytes: UInt64 = 0,
        idleSeconds: Double = 0
    ) {
        self.status = status
        self.loadedModels = loadedModels
        self.memoryBytes = memoryBytes
        self.idleSeconds = idleSeconds
    }
}

public struct WorkerCapabilities: Codable, Sendable, Equatable {
    public let asrProviders: [String]
    public let diarizationProviders: [String]
    public let alignments: [String]
    public let supportedQuantizations: [String]

    enum CodingKeys: String, CodingKey {
        case asrProviders = "asr_providers"
        case diarizationProviders = "diarization_providers"
        case alignments
        case supportedQuantizations = "supported_quantizations"
    }

    public init(
        asrProviders: [String],
        diarizationProviders: [String],
        alignments: [String],
        supportedQuantizations: [String]
    ) {
        self.asrProviders = asrProviders
        self.diarizationProviders = diarizationProviders
        self.alignments = alignments
        self.supportedQuantizations = supportedQuantizations
    }
}

public struct WorkerModelStatus: Codable, Sendable, Equatable {
    public let ready: Bool
    public let models: [String: Bool]
    public let modelSources: [String: String]
    public let details: String?

    enum CodingKeys: String, CodingKey {
        case ready
        case models
        case modelSources = "model_sources"
        case details
    }

    public init(
        ready: Bool,
        models: [String: Bool],
        modelSources: [String: String] = [:],
        details: String? = nil
    ) {
        self.ready = ready
        self.models = models
        self.modelSources = modelSources
        self.details = details
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ready = try container.decode(Bool.self, forKey: .ready)
        self.models = try container.decode([String: Bool].self, forKey: .models)
        self.modelSources = try container.decodeIfPresent([String: String].self, forKey: .modelSources) ?? [:]
        self.details = try container.decodeIfPresent(String.self, forKey: .details)
    }
}

public protocol WorkerClientProtocol: Sendable {
    func health() async throws -> WorkerHealth
    func capabilities() async throws -> WorkerCapabilities
    func modelStatus() async throws -> WorkerModelStatus
    func runJob(_ request: WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error>
    func cancelJob(id: String) async throws
    func forceStop() async
    func unloadModels() async throws
    func shutdown() async throws
}

public extension WorkerClientProtocol {
    func forceStop() async {}
}
