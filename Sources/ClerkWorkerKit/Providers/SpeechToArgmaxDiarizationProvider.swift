import AVFoundation
import ClerkCore
import Foundation

#if canImport(SpeechVAD)
import SpeechVAD
#endif

#if canImport(SpeakerKit)
import SpeakerKit
#endif

public struct HybridDiarizationOutput: Sendable {
    public let speechSwiftSpeakerCount: Int
    public let speechSwiftTurns: [SpeakerTurn]
    public let argmaxTurns: [SpeakerTurn]

    public init(
        speechSwiftSpeakerCount: Int,
        speechSwiftTurns: [SpeakerTurn],
        argmaxTurns: [SpeakerTurn]
    ) {
        self.speechSwiftSpeakerCount = speechSwiftSpeakerCount
        self.speechSwiftTurns = speechSwiftTurns
        self.argmaxTurns = argmaxTurns
    }
}

public protocol SpeechToArgmaxBackend: Sendable {
    func diarize(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> [SpeakerTurn]
    func diarizeDetailed(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> HybridDiarizationOutput
}

public extension SpeechToArgmaxBackend {
    func diarizeDetailed(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> HybridDiarizationOutput {
        let turns = try await diarize(wavURL: wavURL, options: options)
        return HybridDiarizationOutput(
            speechSwiftSpeakerCount: Set(turns.map(\.speakerID)).count,
            speechSwiftTurns: [],
            argmaxTurns: turns
        )
    }
}

public enum SpeechToArgmaxDiarizationError: Error, LocalizedError, Sendable {
    case invalidInput(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidInput(message):
            return "speech-swift + Argmax input error: \(message)"
        }
    }
}

/// Uses speech-swift to estimate the number of speakers, then runs Argmax
/// SpeakerKit with that count to obtain smoother speaker turns.
public actor SpeechToArgmaxDiarizationProvider: DiarizationProvider {
    public nonisolated let id: String = "speech-swift-argmax"

    private let modelsDirectory: URL
    private let bundledModelsDirectory: URL?
    private let injectedBackend: (any SpeechToArgmaxBackend)?
    private var backend: (any SpeechToArgmaxBackend)?
    private var isLoaded = false

    public init(
        modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory,
        bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory,
        backend: (any SpeechToArgmaxBackend)? = nil
    ) {
        self.modelsDirectory = modelsDirectory
        self.bundledModelsDirectory = bundledModelsDirectory
        self.injectedBackend = backend
    }

    public func load() async throws {
        if let injectedBackend {
            backend = injectedBackend
            isLoaded = true
            return
        }

        let manager = ModelManager(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
        let speech = manager.resolveModelDirectory(for: Self.speechModelID)
        let argmax = manager.resolveModelDirectory(for: Self.argmaxModelID)
        var missing: [String] = []
        if speech == nil { missing.append(Self.speechModelID) }
        if argmax == nil { missing.append(Self.argmaxModelID) }
        guard missing.isEmpty, let speech, let argmax else {
            throw NativeMLError.modelFilesMissing(
                modelID: missing.joined(separator: ", "),
                searched: [
                    bundledModelsDirectory?.path ?? "<no bundled models directory>",
                    modelsDirectory.path,
                ]
            )
        }

        backend = Self.makeDefaultBackend(
            speechModelDirectory: speech.url,
            argmaxModelDirectory: argmax.url
        )
        isLoaded = true
    }

    public func unload() async {
        backend = nil
        isLoaded = false
    }

    public func diarize(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> [SpeakerTurn] {
        try await diarizeDetailed(wavURL: wavURL, options: options).argmaxTurns
    }

    public func diarizeDetailed(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> HybridDiarizationOutput {
        if !isLoaded {
            try await load()
        }
        guard let backend else {
            throw NativeMLError.modelNotLoaded(provider: id)
        }
        let raw = try await backend.diarizeDetailed(wavURL: wavURL, options: options)
        let normalizedSpeechSwift = Self.normalizeSpeakerTurns(raw.speechSwiftTurns)
        let normalizedArgmax = Self.normalizeSpeakerTurns(raw.argmaxTurns)
        let inferredCount = max(raw.speechSwiftSpeakerCount, Set(normalizedSpeechSwift.map(\.speakerID)).count)
        return HybridDiarizationOutput(
            speechSwiftSpeakerCount: inferredCount,
            speechSwiftTurns: normalizedSpeechSwift,
            argmaxTurns: normalizedArgmax
        )
    }

    public func loadedModelNames() -> [String] {
        isLoaded ? [Self.speechModelID, Self.argmaxModelID] : []
    }

    public static func normalizeSpeakerTurns(_ turns: [SpeakerTurn]) -> [SpeakerTurn] {
        let sorted = turns.filter { $0.end > $0.start }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.speakerID < $1.speakerID
        }
        var mapping: [String: String] = [:]
        var nextIndex = 0
        return sorted.map { turn in
            let rawID = turn.speakerID.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = rawID.isEmpty ? "unknown" : rawID
            let normalized: String
            if let existing = mapping[key] {
                normalized = existing
            } else {
                normalized = String(format: "SPEAKER_%02d", nextIndex)
                mapping[key] = normalized
                nextIndex += 1
            }
            return SpeakerTurn(start: turn.start, end: turn.end, speakerID: normalized)
        }
    }

    private static let speechModelID = "speech-swift-diarizer"
    private static let argmaxModelID = "argmax-speakerkit"

    private static func makeDefaultBackend(
        speechModelDirectory: URL,
        argmaxModelDirectory: URL
    ) -> any SpeechToArgmaxBackend {
        #if canImport(SpeechVAD) && canImport(SpeakerKit)
        return DefaultSpeechToArgmaxBackend(
            speechModelDirectory: speechModelDirectory,
            argmaxModelDirectory: argmaxModelDirectory
        )
        #else
        return UnsupportedSpeechToArgmaxBackend()
        #endif
    }
}

#if canImport(SpeechVAD) && canImport(SpeakerKit)
private struct DefaultSpeechToArgmaxBackend: SpeechToArgmaxBackend {
    let speechModelDirectory: URL
    let argmaxModelDirectory: URL

    func diarize(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> [SpeakerTurn] {
        try await diarizeDetailed(wavURL: wavURL, options: options).argmaxTurns
    }

    func diarizeDetailed(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> HybridDiarizationOutput {
        let samples = try loadMonoFloat16kSamples(from: wavURL)
        let speech = try runSpeechSwift(samples: samples)
        let argmaxTurns = try await diarizeWithArgmax(
            samples: samples,
            numberOfSpeakers: speech.speakerCount > 0 ? speech.speakerCount : nil
        )
        return HybridDiarizationOutput(
            speechSwiftSpeakerCount: speech.speakerCount,
            speechSwiftTurns: speech.turns,
            argmaxTurns: argmaxTurns
        )
    }

    private func runSpeechSwift(samples: [Float]) throws -> (speakerCount: Int, turns: [SpeakerTurn]) {
        // Keep this pipeline local so its Core ML models are released before
        // Argmax loads its own models. This avoids summing both memory peaks.
        let pipeline = try Community1DiarizationPipeline.fromLocal(
            directory: speechModelDirectory,
            config: .default,
            computeUnits: .cpuAndNeuralEngine
        )
        let result = try pipeline.diarize(
            audio: samples,
            sampleRate: 16_000,
            speakerBounds: .inferred
        )
        let segmentSpeakers = Set(result.segments.map(\.speakerId)).count
        let speakerCount = max(result.numSpeakers, segmentSpeakers)
        let turns = result.segments.map { seg in
            SpeakerTurn(
                start: Double(seg.startTime),
                end: Double(seg.endTime),
                speakerID: String(seg.speakerId)
            )
        }
        return (speakerCount, turns)
    }

    private func diarizeWithArgmax(
        samples: [Float],
        numberOfSpeakers: Int?
    ) async throws -> [SpeakerTurn] {
        let config = PyannoteConfig(
            modelFolder: argmaxModelDirectory.path,
            download: false,
            load: true,
            verbose: false,
            logLevel: .none
        )
        let speakerKit = try await SpeakerKit(config)
        defer {
            Task {
                await speakerKit.unloadModels()
            }
        }
        let result = try await speakerKit.diarize(
            audioArray: samples,
            options: PyannoteDiarizationOptions(
                numberOfSpeakers: numberOfSpeakers,
                useExclusiveReconciliation: false
            )
        )
        return result.segments.map { segment in
            SpeakerTurn(
                start: Double(segment.startTime),
                end: Double(segment.endTime),
                speakerID: String(segment.speaker.speakerId ?? -1)
            )
        }
    }

    private func loadMonoFloat16kSamples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.channelCount == 1, Int(format.sampleRate) == 16_000 else {
            throw SpeechToArgmaxDiarizationError.invalidInput(
                "requires 16 kHz mono PCM, got \(format.sampleRate) Hz / \(format.channelCount) channels"
            )
        }
        guard file.length > 0, file.length <= Int64(UInt32.max) else {
            throw SpeechToArgmaxDiarizationError.invalidInput(
                "received an unsupported WAV frame count"
            )
        }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(file.length)
        ) else {
            throw SpeechToArgmaxDiarizationError.invalidInput(
                "could not allocate the PCM buffer"
            )
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?.pointee else {
            throw SpeechToArgmaxDiarizationError.invalidInput(
                "could not decode PCM as Float32"
            )
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
#else
private struct UnsupportedSpeechToArgmaxBackend: SpeechToArgmaxBackend {
    func diarize(wavURL: URL, options: ClerkCore.DiarizationOptions) async throws -> [SpeakerTurn] {
        throw NativeMLError.nativeMLDisabled(feature: "SpeechVAD + SpeakerKit")
    }
}
#endif
