import ClerkCore
import Foundation

#if canImport(MLXAudioSTT)
import MLXAudioCore
import MLXAudioSTT
#endif

public enum NativeMLError: Error, LocalizedError, Sendable {
    case nativeMLDisabled(feature: String)
    case modelNotLoaded(provider: String)
    case modelFilesMissing(modelID: String, searched: [String])

    public var errorDescription: String? {
        switch self {
        case let .nativeMLDisabled(feature):
            return "Native ML inference (\(feature)) is not enabled in this build. Rebuild with CLERK_ENABLE_NATIVE_ML=1 (e.g. `CLERK_ENABLE_NATIVE_ML=1 swift build`) to link the native ML providers."
        case let .modelNotLoaded(provider):
            return "Model for \(provider) is not loaded; call load() first."
        case let .modelFilesMissing(modelID, searched):
            return "Model files for '\(modelID)' are missing. Download or import them into Application Support. Searched: \(searched.joined(separator: ", "))"
        }
    }
}

public protocol MlxASRBackend: Sendable {
    func load(modelsDirectory: URL, modelID: String, enableForcedAligner: Bool) async throws
    func unload() async
    func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult
}

public actor MlxQwen3ASRProvider: ASRProvider {
    public nonisolated let id: String = "mlx-qwen3-asr"
    public nonisolated let capabilities: ASRCapabilities

    private let modelsDirectory: URL
    private let bundledModelsDirectory: URL?
    private let backend: any MlxASRBackend
    private var loadedModelID: String?
    private var loadedForcedAligner: Bool?

    private static let defaultModelID = "qwen3-asr-1.7b-8bit"
    private static let forcedAlignerModelID = "qwen3-forced-aligner-0.6b-8bit"

    public init(
        modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory,
        bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory,
        backend: (any MlxASRBackend)? = nil
    ) {
        self.modelsDirectory = modelsDirectory
        self.bundledModelsDirectory = bundledModelsDirectory
        self.backend = backend ?? DefaultMlxASRBackend(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
        self.capabilities = ASRCapabilities(
            supportsWordTimestamps: true,
            supportsSegmentTimestamps: true,
            includesDiarization: false,
            modelSpecs: ModelManager.defaultSpecs.filter { $0.id.hasPrefix("qwen3-") }
        )
    }

    public func load() async throws {
        try await load(modelID: Self.defaultModelID, enableForcedAligner: true)
    }

    public func load(modelID: String, enableForcedAligner: Bool) async throws {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedModelID = trimmed.isEmpty ? Self.defaultModelID : trimmed
        let manager = ModelManager(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
        let resolvedRoot = manager.resolveModelDirectory(for: resolvedModelID)?.url.deletingLastPathComponent() ?? modelsDirectory
        try await backend.load(
            modelsDirectory: resolvedRoot,
            modelID: resolvedModelID,
            enableForcedAligner: enableForcedAligner
        )
        loadedModelID = resolvedModelID
        loadedForcedAligner = enableForcedAligner
    }

    public func unload() async {
        await backend.unload()
        loadedModelID = nil
        loadedForcedAligner = nil
    }

    public func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult {
        let trimmed = options.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedModelID = trimmed.isEmpty ? Self.defaultModelID : trimmed
        if loadedModelID != requestedModelID || loadedForcedAligner != options.enableForcedAligner {
            try await load(modelID: requestedModelID, enableForcedAligner: options.enableForcedAligner)
        }
        return try await backend.transcribe(wavURL: wavURL, options: options)
    }

    public func loadedModelNames() -> [String] {
        guard let loadedModelID else { return [] }
        if loadedForcedAligner == true {
            return [loadedModelID, Self.forcedAlignerModelID]
        }
        return [loadedModelID]
    }
}

#if canImport(MLXAudioSTT)
private actor DefaultMlxASRBackend: MlxASRBackend {
    private static let forcedAlignerModelID = "qwen3-forced-aligner-0.6b-8bit"

    private let modelsDirectory: URL
    private let bundledModelsDirectory: URL?
    private var asrModel: Qwen3ASRModel?
    private var forcedAligner: Qwen3ForcedAlignerModel?

    init(modelsDirectory: URL, bundledModelsDirectory: URL?) {
        self.modelsDirectory = modelsDirectory
        self.bundledModelsDirectory = bundledModelsDirectory
    }

    func load(modelsDirectory: URL, modelID: String, enableForcedAligner: Bool) async throws {
        let manager = ModelManager(
            modelsDirectory: self.modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )

        let asrDir: URL
        if let resolved = manager.resolveModelDirectory(for: modelID)?.url {
            asrDir = resolved
        } else {
            let fallbackDir = modelsDirectory.appendingPathComponent(modelID, isDirectory: true)
            if Self.hasModelFiles(at: fallbackDir, modelID: modelID) {
                asrDir = fallbackDir
            } else {
                if let issue = manager.validationIssue(for: modelID) {
                    throw ModelManagerError.invalidImportSource(issue)
                }
                var searched = [fallbackDir.path, manager.modelDirectory(for: modelID).path]
                if let bundledModelsDirectory {
                    searched.insert(bundledModelsDirectory.appendingPathComponent(modelID, isDirectory: true).path, at: 0)
                }
                throw NativeMLError.modelFilesMissing(modelID: modelID, searched: searched)
            }
        }

        asrModel = try await Qwen3ASRModel.fromModelDirectory(asrDir)

        if enableForcedAligner {
            if let alignerDir = manager.resolveModelDirectory(for: Self.forcedAlignerModelID)?.url {
                forcedAligner = try await Qwen3ForcedAlignerModel.fromModelDirectory(alignerDir)
            } else {
                let fallbackAlignerDir = modelsDirectory.appendingPathComponent(Self.forcedAlignerModelID, isDirectory: true)
                if Self.hasModelFiles(at: fallbackAlignerDir, modelID: Self.forcedAlignerModelID) {
                    forcedAligner = try await Qwen3ForcedAlignerModel.fromModelDirectory(fallbackAlignerDir)
                } else {
                    forcedAligner = nil
                }
            }
        } else {
            forcedAligner = nil
        }
    }

    func unload() async {
        asrModel = nil
        forcedAligner = nil
    }

    func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult {
        guard let asrModel else {
            throw NativeMLError.modelNotLoaded(provider: "mlx-qwen3-asr")
        }
        let duration = DiarizationGuard.wavDurationSeconds(url: wavURL) ?? 0
        let (_, audio) = try loadAudioArray(from: wavURL, sampleRate: 16000)

        let outputLanguage: String?
        let trimmedLanguage = options.language.trimmingCharacters(in: .whitespacesAndNewlines)
        let forcedLanguage: String? = (trimmedLanguage.isEmpty || trimmedLanguage.lowercased() == "auto")
            ? nil
            : trimmedLanguage

        let chunks = splitAudioIntoChunks(
            audio,
            sampleRate: 16000,
            chunkDuration: 30.0,
            minChunkDuration: 0.5,
            searchExpandSec: 5.0,
            minWindowMs: 100.0
        )

        var detectedLanguage: String?
        var segments: [TranscriptSegment] = []

        for (chunkAudio, offsetFloat) in chunks {
            try Task.checkCancellation()
            let offsetSec = Double(offsetFloat)
            let chunkDuration = Double(chunkAudio.dim(0)) / 16000.0

            let output = asrModel.generate(
                audio: chunkAudio,
                maxTokens: 1024,
                temperature: 0.0,
                context: "",
                language: forcedLanguage,
                chunkDuration: 35.0,
                minChunkDuration: 0.5
            )
            if detectedLanguage == nil,
               let lang = output.language?.trimmingCharacters(in: .whitespacesAndNewlines),
               !lang.isEmpty {
                detectedLanguage = lang
            }

            let chunkText = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chunkText.isEmpty else {
                continue
            }

            var words: [WordTimestamp]? = nil
            if options.enableForcedAligner, let forcedAligner {
                let alignerLanguage: String
                if let detected = output.language?.trimmingCharacters(in: .whitespacesAndNewlines), !detected.isEmpty {
                    alignerLanguage = detected
                } else if let forcedLanguage {
                    alignerLanguage = forcedLanguage
                } else if Self.containsCJK(chunkText) {
                    alignerLanguage = "Chinese"
                } else {
                    alignerLanguage = "English"
                }
                let aligned = forcedAligner.generate(audio: chunkAudio, text: chunkText, language: alignerLanguage)
                words = aligned.items.map { item in
                    WordTimestamp(
                        word: item.text,
                        start: item.startTime + offsetSec,
                        end: item.endTime + offsetSec
                    )
                }
            }

            segments.append(
                TranscriptSegment(
                    start: offsetSec,
                    end: offsetSec + chunkDuration,
                    text: chunkText,
                    words: words
                )
            )
        }

        outputLanguage = detectedLanguage ?? forcedLanguage
        return TranscriptResult(language: outputLanguage ?? options.language, duration: duration, segments: segments)
    }

    private static func hasModelFiles(at directory: URL, modelID: String) -> Bool {
        let configURL = directory.appendingPathComponent("config.json")
        guard FileManager.default.fileExists(atPath: configURL.path),
              let contents = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else {
            return false
        }
        guard !contents.isEmpty && contents.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            return false
        }
        return (try? ModelManager.validateModelDirectory(directory, for: modelID)) != nil
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x4E00 ... 0x9FFF).contains(v)
                || (0x3400 ... 0x4DBF).contains(v)
                || (0xF900 ... 0xFAFF).contains(v)
        }
    }
}
#else
private struct DefaultMlxASRBackend: MlxASRBackend {
    init(modelsDirectory: URL, bundledModelsDirectory: URL?) {}

    func load(modelsDirectory: URL, modelID: String, enableForcedAligner: Bool) async throws {
        throw NativeMLError.nativeMLDisabled(feature: "MLXAudioSTT / Qwen3ASRModel")
    }

    func unload() async {}

    func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult {
        throw NativeMLError.nativeMLDisabled(feature: "MLXAudioSTT / Qwen3ASRModel")
    }
}
#endif
