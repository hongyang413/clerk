import ClerkCore
import CryptoKit
import Foundation

public enum ModelSource: String, Codable, Sendable {
    case bundled
    case userSupport = "user_support"
    case missing
}

public struct ModelDownloadProgress: Sendable, Equatable {
    public let modelID: String
    public let bytesWritten: Int64
    public let totalBytes: Int64
    public let fractionCompleted: Double
    public let bytesPerSecond: Double
    public let activeSourceName: String?

    public init(
        modelID: String,
        bytesWritten: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double = 0,
        activeSourceName: String? = nil
    ) {
        self.modelID = modelID
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.fractionCompleted = totalBytes > 0 ? min(1.0, Double(bytesWritten) / Double(totalBytes)) : 0
        self.bytesPerSecond = bytesPerSecond
        self.activeSourceName = activeSourceName
    }
}

public struct DetectedLocalModelCache: Sendable, Equatable, Identifiable {
    public var id: String { "\(modelID)::\(directoryURL.path)" }
    public let modelID: String
    public let directoryURL: URL
    public let sourceLabel: String
    public let sizeBytes: Int64

    public init(
        modelID: String,
        directoryURL: URL,
        sourceLabel: String,
        sizeBytes: Int64
    ) {
        self.modelID = modelID
        self.directoryURL = directoryURL
        self.sourceLabel = sourceLabel
        self.sizeBytes = sizeBytes
    }
}

public struct LocalModelCacheRoot: Sendable, Equatable {
    public enum Layout: String, Sendable, Equatable {
        case modelScope
        case huggingFace
    }

    public let url: URL
    public let sourceLabel: String
    public let layout: Layout

    public init(url: URL, sourceLabel: String, layout: Layout) {
        self.url = url
        self.sourceLabel = sourceLabel
        self.layout = layout
    }
}

public enum ModelManagerError: Error, LocalizedError, Sendable {
    case checksumMismatch(modelID: String, expected: String, actual: String)
    case downloadFailed(modelID: String, reason: String)
    case invalidImportSource(String)

    public var errorDescription: String? {
        switch self {
        case let .checksumMismatch(modelID, expected, actual):
            return "SHA-256 verification failed for \(modelID): expected \(expected), got \(actual)"
        case let .downloadFailed(modelID, reason):
            return "Failed to download model \(modelID): \(reason)"
        case let .invalidImportSource(reason):
            return "Invalid model import source: \(reason)"
        }
    }
}

public actor ModelManager {
    private static let downloadingMarkerName = ".clerk_downloading"

    private static func hfFiles(repo: String, entries: [(String, Int64)]) -> [ModelFileArtifact] {
        entries.map { path, size in
            ModelFileArtifact(
                relativePath: path,
                downloadURL: URL(string: "https://huggingface.co/\(repo)/resolve/main/\(path)")!,
                expectedSHA256: nil,
                expectedSizeBytes: size
            )
        }
    }

    public static let defaultSpecs: [ModelArtifactSpec] = [
        ModelArtifactSpec(
            id: "qwen3-asr-1.7b-8bit",
            name: "Qwen3-ASR 1.7B (8-bit)",
            downloadURL: URL(string: "https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/main/model.safetensors")!,
            expectedSHA256: nil,
            expectedSizeBytes: 2_467_856_503,
            files: hfFiles(
                repo: "mlx-community/Qwen3-ASR-1.7B-8bit",
                entries: [
                    ("config.json", 7_188),
                    ("generation_config.json", 142),
                    ("preprocessor_config.json", 330),
                    ("tokenizer_config.json", 12_487),
                    ("chat_template.json", 1_161),
                    ("vocab.json", 2_776_833),
                    ("merges.txt", 1_671_853),
                    ("model.safetensors.index.json", 78_968),
                    ("model.safetensors", 2_463_307_541),
                ]
            )
        ),
        ModelArtifactSpec(
            id: "qwen3-forced-aligner-0.6b-8bit",
            name: "Qwen3-ForcedAligner 0.6B (8-bit)",
            downloadURL: URL(string: "https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit/resolve/main/model.safetensors")!,
            expectedSHA256: nil,
            expectedSizeBytes: 1_276_473_358,
            files: hfFiles(
                repo: "mlx-community/Qwen3-ForcedAligner-0.6B-8bit",
                entries: [
                    ("config.json", 6_940),
                    ("generation_config.json", 115),
                    ("preprocessor_config.json", 330),
                    ("tokenizer_config.json", 12_666),
                    ("chat_template.json", 1_161),
                    ("vocab.json", 2_776_833),
                    ("merges.txt", 1_671_853),
                    ("model.safetensors.index.json", 79_108),
                    ("model.safetensors", 1_271_924_386),
                ]
            )
        ),
        ModelArtifactSpec(
            id: "speech-swift-diarizer",
            name: "speech-swift Community-1 CoreML",
            downloadURL: URL(string: "https://huggingface.co/aufklarer/Pyannote-Community-1-CoreML/resolve/a14e6c420d56e8472850649b016a486fd0acbe81/config.json")!,
            expectedSHA256: nil,
            expectedSizeBytes: 33_699_587
        ),
        ModelArtifactSpec(
            id: "argmax-speakerkit",
            name: "Argmax SpeakerKit CoreML",
            downloadURL: URL(string: "https://huggingface.co/argmaxinc/speakerkit-coreml/resolve/556fc52a13327837688f02289457cded017802e9/speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil")!,
            expectedSHA256: nil,
            expectedSizeBytes: 17_186_640
        ),
    ]

    public static let builtInModelIDs: Set<String> = [
        "speech-swift-diarizer",
        "argmax-speakerkit",
    ]

    public static var userManagedSpecs: [ModelArtifactSpec] {
        defaultSpecs.filter { !builtInModelIDs.contains($0.id) }
    }

    public static var defaultBundledModelsDirectory: URL? {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Models", isDirectory: true))
        }
        if let execURL = Bundle.main.executableURL {
            let adjacent = execURL
                .deletingLastPathComponent()
                .appendingPathComponent("../Resources/Models", isDirectory: true)
                .standardizedFileURL
            candidates.append(adjacent)
        }
        let devBundled = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/BundledModels", isDirectory: true)
        candidates.append(devBundled)
        for candidate in candidates {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                return candidate
            }
        }
        return nil
    }

    public let modelsDirectory: URL
    public let bundledModelsDirectory: URL?
    public let specs: [ModelArtifactSpec]
    private let session: URLSession
    private let retryDelayNanoseconds: UInt64

    public init(
        modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory,
        bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory,
        specs: [ModelArtifactSpec] = ModelManager.defaultSpecs,
        session: URLSession? = nil,
        retryDelayNanoseconds: UInt64 = 300_000_000
    ) {
        self.modelsDirectory = modelsDirectory
        self.bundledModelsDirectory = bundledModelsDirectory
        self.specs = specs
        self.session = session ?? .shared
        self.retryDelayNanoseconds = retryDelayNanoseconds
    }

    public nonisolated func modelDirectory(for modelID: String) -> URL {
        modelsDirectory.appendingPathComponent(modelID, isDirectory: true)
    }

    public nonisolated func resolveModelDirectory(for modelID: String) -> (url: URL, source: ModelSource)? {
        let spec = specs.first(where: { $0.id == modelID })
        if let bundledBase = bundledModelsDirectory {
            let bundledDir = bundledBase.appendingPathComponent(modelID, isDirectory: true)
            if Self.isValidModelDirectory(bundledDir, spec: spec) {
                return (bundledDir, .bundled)
            }
        }
        let userDir = modelDirectory(for: modelID)
        if Self.isValidModelDirectory(userDir, spec: spec) {
            return (userDir, .userSupport)
        }
        return nil
    }

    public func isModelReady(_ spec: ModelArtifactSpec) -> Bool {
        resolveModelDirectory(for: spec.id) != nil
    }

    public func status() -> WorkerModelStatus {
        var map: [String: Bool] = [:]
        var sources: [String: String] = [:]
        var allReady = true
        for spec in specs {
            if let resolved = resolveModelDirectory(for: spec.id) {
                map[spec.id] = true
                sources[spec.id] = resolved.source.rawValue
            } else {
                map[spec.id] = false
                sources[spec.id] = ModelSource.missing.rawValue
                allReady = false
            }
        }
        let details = allReady ? "All models ready" : "Some models missing in \(modelsDirectory.path)"
        return WorkerModelStatus(ready: allReady, models: map, modelSources: sources, details: details)
    }

    public static func displayName(forMirrorBaseURL baseURL: String?) -> String {
        guard let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "Hugging Face"
        }
        let lower = raw.lowercased()
        if lower.contains("modelscope.cn") || lower.contains("modelscope.ai") {
            return "魔搭社区"
        }
        if lower.contains("hf-mirror.com") {
            return "HF-Mirror"
        }
        if lower.contains("huggingface.co") {
            return "Hugging Face"
        }
        let normalized = raw.contains("://") ? raw : "https://\(raw)"
        if let host = URLComponents(string: normalized)?.host, !host.isEmpty {
            return host
        }
        return "自定义镜像"
    }

    public static func resolvedDownloadURL(for rawURL: URL, mirrorBaseURL: String?) -> URL {
        guard let rawMirror = mirrorBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawMirror.isEmpty,
              rawURL.host?.lowercased() == "huggingface.co" else {
            return rawURL
        }

        let normalizedMirror = rawMirror.contains("://") ? rawMirror : "https://\(rawMirror)"
        guard let mirrorComponents = URLComponents(string: normalizedMirror),
              let mirrorHost = mirrorComponents.host,
              var targetComponents = URLComponents(url: rawURL, resolvingAgainstBaseURL: false) else {
            return rawURL
        }

        targetComponents.scheme = mirrorComponents.scheme ?? "https"
        targetComponents.host = mirrorHost
        targetComponents.port = mirrorComponents.port

        let mirrorPath = mirrorComponents.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let lowerHost = mirrorHost.lowercased()

        if lowerHost.hasSuffix("modelscope.cn") || lowerHost.hasSuffix("modelscope.ai") {
            let segments = rawURL.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if segments.count >= 5, segments[2] == "resolve" {
                let owner = segments[0]
                let repo = segments[1]
                let revision = segments[3] == "main" ? "master" : segments[3]
                let filePath = segments[4...].joined(separator: "/")
                let prefix: String
                if !mirrorPath.isEmpty && mirrorPath.lowercased() != "models" {
                    prefix = "/\(mirrorPath)"
                } else {
                    prefix = ""
                }
                targetComponents.path = "\(prefix)/models/\(owner)/\(repo)/resolve/\(revision)/\(filePath)"
                return targetComponents.url ?? rawURL
            }
        }

        if !mirrorPath.isEmpty {
            let originalPath = targetComponents.path.hasPrefix("/") ? targetComponents.path : "/\(targetComponents.path)"
            targetComponents.path = "/\(mirrorPath)\(originalPath)"
        }

        return targetComponents.url ?? rawURL
    }

    public static func resolvedDownloadURL(for spec: ModelArtifactSpec, mirrorBaseURL: String?) -> URL {
        resolvedDownloadURL(for: spec.downloadURL, mirrorBaseURL: mirrorBaseURL)
    }

    private static func buildCandidateMirrors(
        primary: String?,
        fallbacks: [String]
    ) -> [String?] {
        let normalizedPrimary = primary?.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let first: String? = (normalizedPrimary?.isEmpty == false) ? normalizedPrimary : nil

        if fallbacks.isEmpty {
            return [first]
        }

        var result: [String?] = []
        var seen: Set<String> = []

        if let first {
            seen.insert(first.lowercased())
            result.append(first)
        } else {
            seen.insert("https://huggingface.co")
            result.append(nil)
        }

        for candidate in fallbacks {
            let trimmed = candidate
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func fileSizeIfExists(at url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0 else {
            return 0
        }
        return size
    }

    public nonisolated func downloadModel(_ spec: ModelArtifactSpec) -> AsyncThrowingStream<ModelDownloadProgress, Error> {
        downloadModel(spec, mirrorBaseURL: nil, fallbackMirrorBaseURLs: [])
    }

    public nonisolated func downloadModel(
        _ spec: ModelArtifactSpec,
        mirrorBaseURL: String? = nil,
        fallbackMirrorBaseURLs: [String] = []
    ) -> AsyncThrowingStream<ModelDownloadProgress, Error> {
        let baseConfiguration = self.session.configuration
        let targetDir = self.modelDirectory(for: spec.id)
        let retryDelayNs = self.retryDelayNanoseconds
        let candidateMirrors = Self.buildCandidateMirrors(primary: mirrorBaseURL, fallbacks: fallbackMirrorBaseURLs)

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    let markerURL = targetDir.appendingPathComponent(Self.downloadingMarkerName)
                    if !FileManager.default.fileExists(atPath: markerURL.path) {
                        FileManager.default.createFile(atPath: markerURL.path, contents: Data())
                    }

                    let fileList: [ModelFileArtifact]
                    if let files = spec.files, !files.isEmpty {
                        fileList = files
                    } else {
                        let fallbackName = spec.downloadURL.lastPathComponent.isEmpty ? "artifact.bin" : spec.downloadURL.lastPathComponent
                        fileList = [
                            ModelFileArtifact(
                                relativePath: fallbackName,
                                downloadURL: spec.downloadURL,
                                expectedSHA256: spec.expectedSHA256,
                                expectedSizeBytes: spec.expectedSizeBytes
                            ),
                        ]
                    }

                    let sumFileSizes = fileList.reduce(Int64(0)) { $0 + ($1.expectedSizeBytes ?? 0) }
                    let expectedTotalBytes = max(spec.expectedSizeBytes ?? 0, sumFileSizes)
                    let overallStart = Date()
                    var completedBytesBeforeCurrentFile: Int64 = 0
                    var downloadedThisSession: Int64 = 0
                    var preferredMirrorIndex = 0

                    for file in fileList {
                        try Task.checkCancellation()

                        let destinationURL = targetDir.appendingPathComponent(file.relativePath)
                        let parentDir = destinationURL.deletingLastPathComponent()
                        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                        let partURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).part")

                        if FileManager.default.fileExists(atPath: destinationURL.path),
                           !FileManager.default.fileExists(atPath: partURL.path),
                           let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path),
                           let existingDestSize = (attrs[.size] as? NSNumber)?.int64Value,
                           existingDestSize > 0,
                           (file.expectedSizeBytes == nil || existingDestSize == file.expectedSizeBytes) {
                            completedBytesBeforeCurrentFile += existingDestSize
                            let elapsed = max(0.001, Date().timeIntervalSince(overallStart))
                            let sourceName = Self.displayName(forMirrorBaseURL: candidateMirrors[preferredMirrorIndex])
                            continuation.yield(
                                ModelDownloadProgress(
                                    modelID: spec.id,
                                    bytesWritten: completedBytesBeforeCurrentFile,
                                    totalBytes: max(expectedTotalBytes, completedBytesBeforeCurrentFile),
                                    bytesPerSecond: Double(downloadedThisSession) / elapsed,
                                    activeSourceName: sourceName
                                )
                            )
                            continue
                        }

                        var attemptOrder: [Int] = []
                        if !candidateMirrors.isEmpty {
                            for offset in 0..<candidateMirrors.count {
                                attemptOrder.append((preferredMirrorIndex + offset) % candidateMirrors.count)
                            }
                        }

                        var finalFileBytes: Int64 = 0
                        var succeeded = false
                        var lastError: Error?

                        mirrorLoop: for mirrorIndex in attemptOrder {
                            let currentMirror = candidateMirrors[mirrorIndex]
                            let sourceName = Self.displayName(forMirrorBaseURL: currentMirror)
                            let downloadURL = Self.resolvedDownloadURL(for: file.downloadURL, mirrorBaseURL: currentMirror)
                            var didResetRange416 = false
                            var attempt = 0

                            while attempt < 2 {
                                try Task.checkCancellation()
                                let existingPartSize = Self.fileSizeIfExists(at: partURL)

                                var request = URLRequest(url: downloadURL)
                                if existingPartSize > 0 {
                                    request.setValue("bytes=\(existingPartSize)-", forHTTPHeaderField: "Range")
                                }

                                let baseBeforeFile = completedBytesBeforeCurrentFile
                                let sessionBeforeAttempt = downloadedThisSession

                                do {
                                    let result = try await ChunkedFileDownloader.download(
                                        request: request,
                                        partURL: partURL,
                                        existingSize: existingPartSize,
                                        baseConfiguration: baseConfiguration,
                                        modelID: spec.id,
                                        relativePath: file.relativePath,
                                        fallbackFileSize: file.expectedSizeBytes
                                    ) { fileBytesWritten, sessionFileBytes in
                                        let elapsed = max(0.001, Date().timeIntervalSince(overallStart))
                                        let totalSoFar = baseBeforeFile + fileBytesWritten
                                        let totalSessionBytes = sessionBeforeAttempt + sessionFileBytes
                                        continuation.yield(
                                            ModelDownloadProgress(
                                                modelID: spec.id,
                                                bytesWritten: totalSoFar,
                                                totalBytes: max(expectedTotalBytes, totalSoFar),
                                                bytesPerSecond: Double(totalSessionBytes) / elapsed,
                                                activeSourceName: sourceName
                                            )
                                        )
                                    }

                                    downloadedThisSession += result.sessionBytes
                                    finalFileBytes = result.finalFileBytes
                                    preferredMirrorIndex = mirrorIndex
                                    succeeded = true
                                    break mirrorLoop
                                } catch is CancellationError {
                                    throw CancellationError()
                                } catch is RangeNotSatisfiableError {
                                    try? FileManager.default.removeItem(at: partURL)
                                    if !didResetRange416 {
                                        didResetRange416 = true
                                        continue
                                    }
                                    lastError = ModelManagerError.downloadFailed(
                                        modelID: spec.id,
                                        reason: "HTTP status 416 for \(file.relativePath)"
                                    )
                                    break
                                } catch let httpError as HTTPStatusError {
                                    let newPartSize = Self.fileSizeIfExists(at: partURL)
                                    if newPartSize > existingPartSize {
                                        downloadedThisSession += (newPartSize - existingPartSize)
                                    }
                                    lastError = ModelManagerError.downloadFailed(
                                        modelID: spec.id,
                                        reason: "HTTP status \(httpError.statusCode) for \(file.relativePath)"
                                    )
                                    if httpError.statusCode == 403 || httpError.statusCode == 404 || httpError.statusCode == 410 {
                                        break
                                    }
                                    attempt += 1
                                    if attempt < 2 && retryDelayNs > 0 {
                                        try await Task.sleep(nanoseconds: retryDelayNs)
                                    }
                                } catch {
                                    let newPartSize = Self.fileSizeIfExists(at: partURL)
                                    if newPartSize > existingPartSize {
                                        downloadedThisSession += (newPartSize - existingPartSize)
                                    }
                                    lastError = error
                                    attempt += 1
                                    if attempt < 2 && retryDelayNs > 0 {
                                        try await Task.sleep(nanoseconds: retryDelayNs)
                                    }
                                }
                            }
                        }

                        if !succeeded {
                            throw lastError ?? ModelManagerError.downloadFailed(
                                modelID: spec.id,
                                reason: "All mirror sources failed for \(file.relativePath)"
                            )
                        }

                        if let expectedSHA = file.expectedSHA256 {
                            let actualSHA = try Self.computeSHA256(fileURL: partURL)
                            if actualSHA.lowercased() != expectedSHA.lowercased() {
                                try? FileManager.default.removeItem(at: partURL)
                                throw ModelManagerError.checksumMismatch(
                                    modelID: spec.id,
                                    expected: expectedSHA,
                                    actual: actualSHA
                                )
                            }
                        }

                        if Self.itemExistsIncludingBrokenSymlink(at: destinationURL) {
                            try FileManager.default.removeItem(at: destinationURL)
                        }
                        try FileManager.default.moveItem(at: partURL, to: destinationURL)
                        if spec.id.hasPrefix("qwen3-"),
                           file.relativePath == "config.json" || file.relativePath == "tokenizer_config.json" {
                            let staleTokenizerURL = targetDir.appendingPathComponent("tokenizer.json")
                            if Self.itemExistsIncludingBrokenSymlink(at: staleTokenizerURL) {
                                try? FileManager.default.removeItem(at: staleTokenizerURL)
                            }
                        }
                        completedBytesBeforeCurrentFile += finalFileBytes
                    }

                    try? FileManager.default.removeItem(at: markerURL)

                    let elapsed = max(0.001, Date().timeIntervalSince(overallStart))
                    let activeSource = Self.displayName(forMirrorBaseURL: candidateMirrors[preferredMirrorIndex])
                    continuation.yield(
                        ModelDownloadProgress(
                            modelID: spec.id,
                            bytesWritten: completedBytesBeforeCurrentFile,
                            totalBytes: max(expectedTotalBytes, completedBytesBeforeCurrentFile),
                            bytesPerSecond: Double(downloadedThisSession) / elapsed,
                            activeSourceName: activeSource
                        )
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func importModel(id modelID: String, from sourceURL: URL) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw ModelManagerError.invalidImportSource("Source does not exist: \(sourceURL.path)")
        }

        let targetDir = modelDirectory(for: modelID)
        let markerURL = targetDir.appendingPathComponent(Self.downloadingMarkerName)

        if isDir.boolValue {
            let effectiveSource = Self.resolveImportSourceDirectory(sourceURL)
            guard Self.isNonEmptyDirectory(effectiveSource) else {
                throw ModelManagerError.invalidImportSource("Source directory is empty: \(sourceURL.path)")
            }
            try Self.validateModelDirectory(effectiveSource, for: modelID)
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            if Self.itemExistsIncludingBrokenSymlink(at: targetDir) {
                try FileManager.default.removeItem(at: targetDir)
            }
            try Self.copyDereferencingSymlinks(from: effectiveSource, to: targetDir)
            try? FileManager.default.removeItem(at: markerURL)
        } else {
            let resolvedFile = sourceURL.resolvingSymlinksInPath()
            guard FileManager.default.fileExists(atPath: resolvedFile.path) else {
                throw ModelManagerError.invalidImportSource("Broken symlink or missing file: \(sourceURL.path)")
            }
            let attrs = try FileManager.default.attributesOfItem(atPath: resolvedFile.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                throw ModelManagerError.invalidImportSource("Source file is empty: \(sourceURL.path)")
            }
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            let destFile = targetDir.appendingPathComponent(sourceURL.lastPathComponent)
            if Self.itemExistsIncludingBrokenSymlink(at: destFile) {
                try FileManager.default.removeItem(at: destFile)
            }
            try FileManager.default.copyItem(at: resolvedFile, to: destFile)
            try? FileManager.default.removeItem(at: markerURL)
        }
    }

    public func deleteModel(id modelID: String) throws {
        let targetDir = modelDirectory(for: modelID)
        if Self.itemExistsIncludingBrokenSymlink(at: targetDir) {
            try FileManager.default.removeItem(at: targetDir)
        }
    }

    public static func computeSHA256(fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func verifySHA256(fileURL: URL, expectedHex: String) throws -> Bool {
        let actual = try computeSHA256(fileURL: fileURL)
        return actual.lowercased() == expectedHex.lowercased()
    }

    private static func copyDereferencingSymlinks(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        let realSource = sourceURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: realSource.path, isDirectory: &isDir) else {
            throw ModelManagerError.invalidImportSource("Missing or broken symlink target: \(sourceURL.path)")
        }

        if isDir.boolValue {
            try fm.createDirectory(at: destinationURL, withIntermediateDirectories: true)
            let children = try fm.contentsOfDirectory(
                at: realSource,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
            for child in children {
                let targetChild = destinationURL.appendingPathComponent(child.lastPathComponent)
                try copyDereferencingSymlinks(from: child, to: targetChild)
            }
        } else {
            if itemExistsIncludingBrokenSymlink(at: destinationURL) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.copyItem(at: realSource, to: destinationURL)
        }
    }

    private static func itemExistsIncludingBrokenSymlink(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    public nonisolated func validationIssue(for modelID: String) -> String? {
        if resolveModelDirectory(for: modelID) != nil {
            return nil
        }
        let userDir = modelDirectory(for: modelID)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: userDir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let marker = userDir.appendingPathComponent(Self.downloadingMarkerName)
        if FileManager.default.fileExists(atPath: marker.path) {
            return nil
        }
        do {
            try Self.validateModelDirectory(userDir, for: modelID)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public static func validateModelDirectory(_ directory: URL, for modelID: String) throws {
        if modelID == "speech-swift-diarizer" {
            try validateRequiredFiles(
                in: directory,
                modelID: modelID,
                paths: [
                    "config.json",
                    "plda.safetensors",
                    "embedding.mlmodelc/model.mil",
                    "embedding.mlmodelc/weights/weight.bin",
                    "segmentation.mlmodelc/model.mil",
                    "segmentation.mlmodelc/weights/weight.bin",
                ]
            )
            return
        }
        if modelID == "argmax-speakerkit" {
            try validateRequiredFiles(
                in: directory,
                modelID: modelID,
                paths: [
                    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil",
                    "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin",
                    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/model.mil",
                    "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/weights/weight.bin",
                    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil",
                    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil",
                    "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin",
                    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil",
                    "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin",
                ]
            )
            return
        }

        let isASR = modelID.hasPrefix("qwen3-asr")
        let isForcedAlignerTarget = modelID.hasPrefix("qwen3-forced-aligner")
        guard isASR || isForcedAlignerTarget else {
            return
        }

        let configURL = directory.appendingPathComponent("config.json").resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: configURL.path),
              let configData = try? Data(contentsOf: configURL),
              let json = (try? JSONSerialization.jsonObject(with: configData)) as? [String: Any] else {
            throw ModelManagerError.invalidImportSource("所选目录缺少有效的 config.json，请确认选择了完整的模型目录。")
        }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let hasSafetensors = contents.contains {
            $0.lastPathComponent.hasSuffix(".safetensors")
                && FileManager.default.fileExists(atPath: $0.path)
        }
        guard hasSafetensors else {
            throw ModelManagerError.invalidImportSource("所选目录缺少模型权重文件（.safetensors），请确认选择了完整的模型目录。")
        }

        let thinker = json["thinker_config"] as? [String: Any]
        let topModelType = json["model_type"] as? String
        let thinkerModelType = thinker?["model_type"] as? String
        let hasTimestampToken = json["timestamp_token_id"] != nil || thinker?["timestamp_token_id"] != nil
        let hasClassifyNum = json["classify_num"] != nil || thinker?["classify_num"] != nil
        let isForcedAligner = hasTimestampToken
            || hasClassifyNum
            || topModelType == "qwen3_forced_aligner"
            || thinkerModelType == "qwen3_forced_aligner"

        if isASR && isForcedAligner {
            throw ModelManagerError.invalidImportSource("所选目录是 ForcedAligner 时间戳对齐模型，不能用于语音识别（ASR）；请选择 Qwen3-ASR 目录（如 Qwen3-ASR-1.7B）。")
        }
        if isForcedAlignerTarget && !isForcedAligner {
            throw ModelManagerError.invalidImportSource("所选目录不是 ForcedAligner 时间戳对齐模型，不能用于时间戳对齐；请选择 Qwen3-ForcedAligner 目录。")
        }
    }

    private static func validateRequiredFiles(
        in directory: URL,
        modelID: String,
        paths: [String]
    ) throws {
        for relativePath in paths {
            let url = directory.appendingPathComponent(relativePath)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value,
                  size > 0 else {
                throw ModelManagerError.invalidImportSource(
                    "\(modelID) 缺少必要模型文件：\(relativePath)"
                )
            }
        }
    }

    private static func resolveImportSourceDirectory(_ sourceURL: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: sourceURL.appendingPathComponent("config.json").path) {
            return sourceURL
        }
        let snapshotsDir = sourceURL.appendingPathComponent("snapshots", isDirectory: true)
        var isSnapshotsDir: ObjCBool = false
        guard fm.fileExists(atPath: snapshotsDir.path, isDirectory: &isSnapshotsDir), isSnapshotsDir.boolValue else {
            return sourceURL
        }

        let refsMain = sourceURL.appendingPathComponent("refs/main")
        if let rawRev = try? String(contentsOf: refsMain, encoding: .utf8) {
            let rev = rawRev.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rev.isEmpty {
                let candidate = snapshotsDir.appendingPathComponent(rev, isDirectory: true)
                var isCandidateDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isCandidateDir), isCandidateDir.boolValue {
                    return candidate
                }
            }
        }

        if let subdirs = try? fm.contentsOfDirectory(
            at: snapshotsDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            let matching = subdirs
                .filter { url in
                    var isDir: ObjCBool = false
                    return fm.fileExists(atPath: url.path, isDirectory: &isDir)
                        && isDir.boolValue
                        && fm.fileExists(atPath: url.appendingPathComponent("config.json").path)
                }
                .sorted { lhs, rhs in
                    let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return lhsDate > rhsDate
                }
            if let first = matching.first {
                return first
            }
        }

        return sourceURL
    }

    private static func isValidModelDirectory(_ url: URL, spec: ModelArtifactSpec?) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let marker = url.appendingPathComponent(downloadingMarkerName)
        if FileManager.default.fileExists(atPath: marker.path) {
            return false
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), !contents.isEmpty else {
            return false
        }

        // Reject directories containing dangling symlinks
        for child in contents {
            if !FileManager.default.fileExists(atPath: child.path) {
                return false
            }
        }

        if let files = spec?.files {
            if files.contains(where: { $0.relativePath == "config.json" }) {
                let configURL = url.appendingPathComponent("config.json")
                if !FileManager.default.fileExists(atPath: configURL.path) {
                    return false
                }
            }
            if files.contains(where: { $0.relativePath.hasSuffix(".safetensors") }) {
                let hasSafetensors = contents.contains {
                    $0.lastPathComponent.hasSuffix(".safetensors")
                        && FileManager.default.fileExists(atPath: $0.path)
                }
                if !hasSafetensors {
                    return false
                }
            }
        }

        if let modelID = spec?.id {
            guard (try? Self.validateModelDirectory(url, for: modelID)) != nil else {
                return false
            }
        }

        return true
    }

    private static func isNonEmptyDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let marker = url.appendingPathComponent(downloadingMarkerName)
        if FileManager.default.fileExists(atPath: marker.path) {
            return false
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return !contents.isEmpty
    }

    // MARK: - Local Cache Auto-Detection

    public static func defaultLocalCacheRoots(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [LocalModelCacheRoot] {
        var roots: [LocalModelCacheRoot] = []
        var seen: Set<String> = []

        func appendRoot(_ url: URL, sourceLabel: String, layout: LocalModelCacheRoot.Layout) {
            let key = "\(layout.rawValue)::\(url.standardizedFileURL.path)"
            if seen.insert(key).inserted {
                roots.append(LocalModelCacheRoot(url: url, sourceLabel: sourceLabel, layout: layout))
            }
        }

        if let msCache = environment["MODELSCOPE_CACHE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !msCache.isEmpty {
            appendRoot(URL(fileURLWithPath: msCache, isDirectory: true), sourceLabel: "ModelScope 缓存", layout: .modelScope)
        }
        appendRoot(
            homeDirectory.appendingPathComponent(".cache/modelscope", isDirectory: true),
            sourceLabel: "ModelScope 缓存",
            layout: .modelScope
        )

        if let hfHubCache = environment["HUGGINGFACE_HUB_CACHE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hfHubCache.isEmpty {
            appendRoot(URL(fileURLWithPath: hfHubCache, isDirectory: true), sourceLabel: "Hugging Face 缓存", layout: .huggingFace)
        } else if let hfHome = environment["HF_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !hfHome.isEmpty {
            appendRoot(
                URL(fileURLWithPath: hfHome, isDirectory: true).appendingPathComponent("hub", isDirectory: true),
                sourceLabel: "Hugging Face 缓存",
                layout: .huggingFace
            )
        }
        appendRoot(
            homeDirectory.appendingPathComponent(".cache/huggingface/hub", isDirectory: true),
            sourceLabel: "Hugging Face 缓存",
            layout: .huggingFace
        )

        return roots
    }

    public static func detectLocalCachedModels(
        for specs: [ModelArtifactSpec] = ModelManager.userManagedSpecs,
        searchRoots: [LocalModelCacheRoot]? = nil
    ) -> [String: DetectedLocalModelCache] {
        let roots = searchRoots ?? defaultLocalCacheRoots()
        let fm = FileManager.default
        var detected: [String: DetectedLocalModelCache] = [:]

        for spec in specs {
            guard let (owner, repo) = parseRepoIdentifier(from: spec.downloadURL) else {
                continue
            }

            let escapedRepo = repo.replacingOccurrences(of: ".", with: "___")
            for root in roots {
                let candidates: [URL]
                switch root.layout {
                case .modelScope:
                    candidates = [
                        root.url.appendingPathComponent("hub/models/\(owner)/\(repo)", isDirectory: true),
                        root.url.appendingPathComponent("hub/\(owner)/\(repo)", isDirectory: true),
                        root.url.appendingPathComponent("hub/models/\(owner)/\(escapedRepo)", isDirectory: true),
                        root.url.appendingPathComponent("hub/\(owner)/\(escapedRepo)", isDirectory: true),
                    ]
                case .huggingFace:
                    candidates = [
                        root.url.appendingPathComponent("models--\(owner)--\(repo)", isDirectory: true),
                    ]
                }

                var matched = false
                for candidate in candidates {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else {
                        continue
                    }
                    let resolvedDir = resolveImportSourceDirectory(candidate)
                    guard isValidModelDirectory(resolvedDir, spec: spec),
                          !directoryContainsIncompleteFiles(resolvedDir) else {
                        continue
                    }
                    let totalSize = directoryRegularFileSize(at: resolvedDir)
                    guard totalSize > 0 else { continue }
                    detected[spec.id] = DetectedLocalModelCache(
                        modelID: spec.id,
                        directoryURL: resolvedDir,
                        sourceLabel: root.sourceLabel,
                        sizeBytes: totalSize
                    )
                    matched = true
                    break
                }
                if matched {
                    break
                }
            }
        }

        return detected
    }

    public func detectMissingLocalCachedModels(
        searchRoots: [LocalModelCacheRoot]? = nil
    ) -> [String: DetectedLocalModelCache] {
        let missingSpecs = Self.userManagedSpecs.filter { !isModelReady($0) }
        guard !missingSpecs.isEmpty else { return [:] }
        return Self.detectLocalCachedModels(for: missingSpecs, searchRoots: searchRoots)
    }

    private static func parseRepoIdentifier(from url: URL) -> (owner: String, repo: String)? {
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.count >= 5, segments[2] == "resolve" else {
            return nil
        }
        return (segments[0], segments[1])
    }

    private static func directoryContainsIncompleteFiles(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return false
        }
        let incompleteSuffixes = [".incomplete", ".part", ".tmp"]
        return entries.contains { url in
            let lower = url.lastPathComponent.lowercased()
            return incompleteSuffixes.contains(where: { lower.hasSuffix($0) })
        }
    }

    private static func directoryRegularFileSize(at directory: URL) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        guard let children = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        for child in children {
            let resolved = child.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                total += directoryRegularFileSize(at: resolved)
            } else if let attrs = try? fm.attributesOfItem(atPath: resolved.path),
                      let size = (attrs[.size] as? NSNumber)?.int64Value {
                total += size
            }
        }
        return total
    }
}

// MARK: - Chunked URLSessionDataDelegate Downloader

private struct RangeNotSatisfiableError: Error {}

private struct HTTPStatusError: Error {
    let statusCode: Int
}

private struct ChunkedDownloadResult: Sendable {
    let finalFileBytes: Int64
    let sessionBytes: Int64
}

private final class ChunkedFileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let partURL: URL
    private let existingSize: Int64
    private let modelID: String
    private let relativePath: String
    private let fallbackFileSize: Int64?
    private let onProgress: @Sendable (Int64, Int64) -> Void

    private var continuation: CheckedContinuation<ChunkedDownloadResult, Error>?
    private var hasResumed = false
    private var urlSession: URLSession?
    private var dataTask: URLSessionDataTask?
    private var fileHandle: FileHandle?
    private var totalWritten: Int64 = 0
    private var sessionBytes: Int64 = 0
    private var expectedTotalBytes: Int64 = 0
    private var lastEmitTime = Date.distantPast

    private init(
        partURL: URL,
        existingSize: Int64,
        modelID: String,
        relativePath: String,
        fallbackFileSize: Int64?,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.partURL = partURL
        self.existingSize = existingSize
        self.modelID = modelID
        self.relativePath = relativePath
        self.fallbackFileSize = fallbackFileSize
        self.onProgress = onProgress
        super.init()
    }

    static func download(
        request: URLRequest,
        partURL: URL,
        existingSize: Int64,
        baseConfiguration: URLSessionConfiguration,
        modelID: String,
        relativePath: String,
        fallbackFileSize: Int64?,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> ChunkedDownloadResult {
        let downloader = ChunkedFileDownloader(
            partURL: partURL,
            existingSize: existingSize,
            modelID: modelID,
            relativePath: relativePath,
            fallbackFileSize: fallbackFileSize,
            onProgress: onProgress
        )

        let config = (baseConfiguration.copy() as? URLSessionConfiguration) ?? .default
        if config.timeoutIntervalForRequest <= 60 {
            config.timeoutIntervalForRequest = 60
        }
        if config.timeoutIntervalForResource <= 604_800 {
            config.timeoutIntervalForResource = max(config.timeoutIntervalForResource, 3600)
        }

        let queue = OperationQueue()
        queue.name = "io.github.hongyang413.clerk.model-download.\(modelID)"
        queue.maxConcurrentOperationCount = 1

        let session = URLSession(configuration: config, delegate: downloader, delegateQueue: queue)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                downloader.start(session: session, request: request, continuation: continuation)
            }
        } onCancel: {
            downloader.cancel()
        }
    }

    private func start(
        session: URLSession,
        request: URLRequest,
        continuation: CheckedContinuation<ChunkedDownloadResult, Error>
    ) {
        lock.lock()
        self.urlSession = session
        self.continuation = continuation
        let task = session.dataTask(with: request)
        self.dataTask = task
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        lock.lock()
        let task = dataTask
        let session = urlSession
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finishWithError(ModelManagerError.downloadFailed(modelID: modelID, reason: "Non-HTTP response for \(relativePath)"))
            completionHandler(.cancel)
            return
        }

        if http.statusCode == 416 && existingSize > 0 {
            finishWithError(RangeNotSatisfiableError())
            completionHandler(.cancel)
            return
        }

        let isPartial = http.statusCode == 206 && existingSize > 0
        guard http.statusCode == 200 || isPartial else {
            finishWithError(HTTPStatusError(statusCode: http.statusCode))
            completionHandler(.cancel)
            return
        }

        do {
            let handle: FileHandle
            let initialWritten: Int64
            if isPartial {
                handle = try FileHandle(forWritingTo: partURL)
                try handle.seekToEnd()
                initialWritten = existingSize
            } else {
                FileManager.default.createFile(atPath: partURL.path, contents: nil)
                handle = try FileHandle(forWritingTo: partURL)
                initialWritten = 0
            }

            let resolvedTotal = Self.resolveTotalBytes(
                response: http,
                isPartial: isPartial,
                existingSize: existingSize,
                fallbackExpectedSize: fallbackFileSize
            )

            lock.lock()
            self.fileHandle = handle
            self.totalWritten = initialWritten
            self.expectedTotalBytes = resolvedTotal
            self.lastEmitTime = Date()
            lock.unlock()

            completionHandler(.allow)
        } catch {
            finishWithError(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }

        lock.lock()
        guard !hasResumed, let handle = fileHandle else {
            lock.unlock()
            return
        }
        lock.unlock()

        do {
            try handle.write(contentsOf: data)
        } catch {
            dataTask.cancel()
            finishWithError(error)
            return
        }

        let chunkLen = Int64(data.count)
        let now = Date()
        var shouldEmit = false
        var currentTotal: Int64 = 0
        var currentSession: Int64 = 0

        lock.lock()
        totalWritten += chunkLen
        sessionBytes += chunkLen
        if now.timeIntervalSince(lastEmitTime) >= 0.1 {
            lastEmitTime = now
            shouldEmit = true
            currentTotal = totalWritten
            currentSession = sessionBytes
        }
        lock.unlock()

        if shouldEmit {
            onProgress(currentTotal, currentSession)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                finishWithError(CancellationError())
            } else {
                finishWithError(error)
            }
            return
        }

        lock.lock()
        let handle = fileHandle
        fileHandle = nil
        let finalBytes = totalWritten
        let finalSession = sessionBytes
        lock.unlock()

        do {
            try handle?.synchronize()
            try handle?.close()
        } catch {
            finishWithError(error)
            return
        }

        onProgress(finalBytes, finalSession)
        finishWithResult(ChunkedDownloadResult(finalFileBytes: finalBytes, sessionBytes: finalSession))
    }

    private func finishWithResult(_ result: ChunkedDownloadResult) {
        lock.lock()
        guard !hasResumed else {
            lock.unlock()
            return
        }
        hasResumed = true
        let cont = continuation
        continuation = nil
        let handle = fileHandle
        fileHandle = nil
        let session = urlSession
        urlSession = nil
        dataTask = nil
        lock.unlock()

        try? handle?.close()
        session?.finishTasksAndInvalidate()
        cont?.resume(returning: result)
    }

    private func finishWithError(_ error: Error) {
        lock.lock()
        guard !hasResumed else {
            lock.unlock()
            return
        }
        hasResumed = true
        let cont = continuation
        continuation = nil
        let handle = fileHandle
        fileHandle = nil
        let session = urlSession
        urlSession = nil
        dataTask = nil
        lock.unlock()

        try? handle?.close()
        session?.invalidateAndCancel()
        cont?.resume(throwing: error)
    }

    private static func resolveTotalBytes(
        response: HTTPURLResponse,
        isPartial: Bool,
        existingSize: Int64,
        fallbackExpectedSize: Int64?
    ) -> Int64 {
        if isPartial,
           let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = contentRange.lastIndex(of: "/"),
           let total = Int64(contentRange[contentRange.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)) {
            return total
        }
        if response.expectedContentLength > 0 {
            return isPartial ? existingSize + response.expectedContentLength : response.expectedContentLength
        }
        return fallbackExpectedSize ?? 0
    }
}
