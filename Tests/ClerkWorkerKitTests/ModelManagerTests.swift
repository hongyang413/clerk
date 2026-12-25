import ClerkCore
import CryptoKit
import Foundation
import Testing
@testable import ClerkWorkerKit

private final class MockModelURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("ModelManager Bundled, Mirror, Resume & Import", .serialized)
struct ModelManagerTests {
    @Test("Two-tier lookup priority: bundled overrides userSupport and populates modelSources")
    func twoTierLookupPriority() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-tier-\(UUID().uuidString)")
        let bundledDir = root.appendingPathComponent("bundled", isDirectory: true)
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Model A exists in BOTH bundled and user -> bundled wins
        let bundledA = bundledDir.appendingPathComponent("model-a", isDirectory: true)
        let userA = userDir.appendingPathComponent("model-a", isDirectory: true)
        try FileManager.default.createDirectory(at: bundledA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userA, withIntermediateDirectories: true)
        try Data("bundled-a".utf8).write(to: bundledA.appendingPathComponent("weights.bin"))
        try Data("user-a".utf8).write(to: userA.appendingPathComponent("weights.bin"))

        // Model B exists only in user -> user_support
        let userB = userDir.appendingPathComponent("model-b", isDirectory: true)
        try FileManager.default.createDirectory(at: userB, withIntermediateDirectories: true)
        try Data("user-b".utf8).write(to: userB.appendingPathComponent("weights.bin"))

        let specs = [
            ModelArtifactSpec(id: "model-a", name: "A", downloadURL: URL(string: "https://huggingface.co/org/a/resolve/main/w.bin")!),
            ModelArtifactSpec(id: "model-b", name: "B", downloadURL: URL(string: "https://huggingface.co/org/b/resolve/main/w.bin")!),
            ModelArtifactSpec(id: "model-c", name: "C", downloadURL: URL(string: "https://huggingface.co/org/c/resolve/main/w.bin")!),
        ]

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: bundledDir, specs: specs)

        let resolvedA = manager.resolveModelDirectory(for: "model-a")
        #expect(resolvedA?.source == .bundled)
        #expect(resolvedA?.url.standardizedFileURL == bundledA.standardizedFileURL)

        let resolvedB = manager.resolveModelDirectory(for: "model-b")
        #expect(resolvedB?.source == .userSupport)
        #expect(resolvedB?.url.standardizedFileURL == userB.standardizedFileURL)

        #expect(manager.resolveModelDirectory(for: "model-c") == nil)

        let status = await manager.status()
        #expect(status.ready == false)
        #expect(status.models == ["model-a": true, "model-b": true, "model-c": false])
        #expect(status.modelSources == [
            "model-a": "bundled",
            "model-b": "user_support",
            "model-c": "missing",
        ])
    }

    @Test("Mirror URL rewriting rewrites huggingface.co to ModelScope, hf-mirror, and custom mirrors")
    func mirrorURLRewriting() {
        let spec = ModelArtifactSpec(
            id: "m1",
            name: "M1",
            downloadURL: URL(string: "https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/main/model.safetensors")!
        )

        let modelScope = ModelManager.resolvedDownloadURL(for: spec, mirrorBaseURL: "https://www.modelscope.cn")
        #expect(modelScope.absoluteString == "https://www.modelscope.cn/models/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/master/model.safetensors")

        let pinnedURL = URL(string: "https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/a8379a2e2f9e/config.json")!
        let pinnedMS = ModelManager.resolvedDownloadURL(for: pinnedURL, mirrorBaseURL: "https://www.modelscope.cn")
        #expect(pinnedMS.absoluteString == "https://www.modelscope.cn/models/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/a8379a2e2f9e/config.json")

        let mirror1 = ModelManager.resolvedDownloadURL(for: spec, mirrorBaseURL: "https://hf-mirror.com")
        #expect(mirror1.absoluteString == "https://hf-mirror.com/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/main/model.safetensors")

        let custom = ModelManager.resolvedDownloadURL(for: spec, mirrorBaseURL: "https://mirror.internal.local:8443/hf/")
        #expect(custom.absoluteString == "https://mirror.internal.local:8443/hf/mlx-community/Qwen3-ASR-1.7B-8bit/resolve/main/model.safetensors")

        let unchanged = ModelManager.resolvedDownloadURL(for: spec, mirrorBaseURL: nil)
        #expect(unchanged == spec.downloadURL)

        #expect(ModelManager.displayName(forMirrorBaseURL: "https://www.modelscope.cn") == "魔搭社区")
        #expect(ModelManager.displayName(forMirrorBaseURL: "https://hf-mirror.com") == "HF-Mirror")
        #expect(ModelManager.displayName(forMirrorBaseURL: "https://huggingface.co") == "Hugging Face")
        #expect(ModelManager.displayName(forMirrorBaseURL: nil) == "Hugging Face")
    }

    @Test("Range resume appends 206 Partial Content to .part file and verifies SHA-256")
    func rangeResumeDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-resume-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fullPayload = Data("hello-resumed-model-weights".utf8)
        let prefix = fullPayload.prefix(6) // "hello-"
        let remainder = fullPayload.dropFirst(6) // "resumed-model-weights"
        let expectedSHA = SHA256.hash(data: fullPayload).map { String(format: "%02x", $0) }.joined()

        let modelDir = userDir.appendingPathComponent("qwen-test", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        let partURL = modelDir.appendingPathComponent(".weights.bin.part")
        try prefix.write(to: partURL)

        let spec = ModelArtifactSpec(
            id: "qwen-test",
            name: "Qwen Test",
            downloadURL: URL(string: "https://huggingface.co/org/repo/resolve/main/weights.bin")!,
            expectedSHA256: expectedSHA,
            expectedSizeBytes: Int64(fullPayload.count)
        )

        let capturedRange = CapturedValue<String>()
        let capturedURL = CapturedValue<URL>()

        MockModelURLProtocol.handler = { request in
            if let range = request.value(forHTTPHeaderField: "Range") {
                capturedRange.set(range)
            }
            if let url = request.url {
                capturedURL.set(url)
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Length": "\(remainder.count)",
                    "Content-Range": "bytes 6-\(fullPayload.count - 1)/\(fullPayload.count)",
                ]
            )!
            return (response, Data(remainder))
        }
        defer { MockModelURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let session = URLSession(configuration: config)

        let manager = ModelManager(
            modelsDirectory: userDir,
            bundledModelsDirectory: nil,
            specs: [spec],
            session: session
        )

        var progressEvents: [ModelDownloadProgress] = []
        for try await progress in manager.downloadModel(spec, mirrorBaseURL: "https://hf-mirror.com") {
            progressEvents.append(progress)
        }

        #expect(capturedRange.get() == "bytes=6-")
        #expect(capturedURL.get()?.host == "hf-mirror.com")
        #expect(!progressEvents.isEmpty)
        #expect(progressEvents.last?.bytesWritten == Int64(fullPayload.count))
        #expect((progressEvents.last?.bytesPerSecond ?? 0) > 0)

        let finalFile = modelDir.appendingPathComponent("weights.bin")
        #expect(FileManager.default.fileExists(atPath: finalFile.path))
        #expect(!FileManager.default.fileExists(atPath: partURL.path))
        #expect(try Data(contentsOf: finalFile) == fullPayload)
    }

    @Test("importModel supports both directory and single-file import")
    func importModelDirectoryAndFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-import-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let sourceDir = root.appendingPathComponent("src-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("dir-weights".utf8).write(to: sourceDir.appendingPathComponent("model.safetensors"))
        let singleFile = root.appendingPathComponent("single.bin")
        try Data("single-weights".utf8).write(to: singleFile)

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)

        try await manager.importModel(id: "dir-model", from: sourceDir)
        let importedDirFile = userDir.appendingPathComponent("dir-model/model.safetensors")
        #expect(try Data(contentsOf: importedDirFile) == Data("dir-weights".utf8))

        try await manager.importModel(id: "file-model", from: singleFile)
        let importedSingleFile = userDir.appendingPathComponent("file-model/single.bin")
        #expect(try Data(contentsOf: importedSingleFile) == Data("single-weights".utf8))
    }

    @Test("Multi-file repository download creates nested directories, skips completed files, and clears downloading marker")
    func multiFileRepositoryDownloadAndResume() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-multifile-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let configPayload = Data("{\"ok\":true}".utf8)
        let weightPayload = Data("coreml-weight-binary".utf8)

        let modelDir = userDir.appendingPathComponent("fluidaudio-test", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try configPayload.write(to: modelDir.appendingPathComponent("config.json"))

        let spec = ModelArtifactSpec(
            id: "fluidaudio-test",
            name: "FluidAudio Test",
            downloadURL: URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/main/config.json")!,
            expectedSizeBytes: Int64(configPayload.count + weightPayload.count),
            files: [
                ModelFileArtifact(
                    relativePath: "config.json",
                    downloadURL: URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/main/config.json")!,
                    expectedSizeBytes: Int64(configPayload.count)
                ),
                ModelFileArtifact(
                    relativePath: "pyannote_segmentation.mlmodelc/weights/weight.bin",
                    downloadURL: URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/main/pyannote_segmentation.mlmodelc/weights/weight.bin")!,
                    expectedSizeBytes: Int64(weightPayload.count)
                ),
            ]
        )

        let requestedPaths = CapturedList<String>()
        MockModelURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)
            let data = path.hasSuffix("weight.bin") ? weightPayload : configPayload
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(data.count)"]
            )!
            return (response, data)
        }
        defer { MockModelURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let session = URLSession(configuration: config)
        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil, specs: [spec], session: session)

        for try await _ in manager.downloadModel(spec, mirrorBaseURL: "https://hf-mirror.com") {}

        // config.json already matched expectedSizeBytes, so only weight.bin should be fetched
        #expect(requestedPaths.all().count == 1)
        #expect(requestedPaths.all().first?.hasSuffix("pyannote_segmentation.mlmodelc/weights/weight.bin") == true)

        let weightDest = modelDir.appendingPathComponent("pyannote_segmentation.mlmodelc/weights/weight.bin")
        #expect(try Data(contentsOf: weightDest) == weightPayload)
        #expect(!FileManager.default.fileExists(atPath: modelDir.appendingPathComponent(".clerk_downloading").path))
        #expect(await manager.isModelReady(spec) == true)
    }

    @Test("importModel dereferences HuggingFace-style relative symlinks")
    func importModelDereferencesSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-symlink-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let blobsDir = root.appendingPathComponent("blobs", isDirectory: true)
        let snapshotDir = root.appendingPathComponent("snapshots/abc123", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let blobFile = blobsDir.appendingPathComponent("sha256blob")
        try Data("dereferenced-safetensors".utf8).write(to: blobFile)
        let symlinkPath = snapshotDir.appendingPathComponent("model.safetensors").path
        try FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: "../../blobs/sha256blob")

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        try await manager.importModel(id: "qwen-symlink", from: snapshotDir)

        let imported = userDir.appendingPathComponent("qwen-symlink/model.safetensors")
        let attrs = try FileManager.default.attributesOfItem(atPath: imported.path)
        #expect(attrs[.type] as? FileAttributeType == .typeRegular)
        #expect(try Data(contentsOf: imported) == Data("dereferenced-safetensors".utf8))
    }

    @Test("Built-in diarizers are excluded from userManagedSpecs and resolved as bundled")
    func builtInDiarizerExcludedFromUserManagedSpecs() async throws {
        #expect(ModelManager.builtInModelIDs.contains("speech-swift-diarizer"))
        #expect(ModelManager.builtInModelIDs.contains("argmax-speakerkit"))
        let userIDs = Set(ModelManager.userManagedSpecs.map(\.id))
        #expect(!userIDs.contains("speech-swift-diarizer"))
        #expect(!userIDs.contains("argmax-speakerkit"))
        #expect(userIDs.contains("qwen3-asr-1.7b-8bit"))
        #expect(userIDs.contains("qwen3-forced-aligner-0.6b-8bit"))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-builtin-\(UUID().uuidString)")
        let bundledDir = root.appendingPathComponent("bundled", isDirectory: true)
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let speechDir = bundledDir.appendingPathComponent("speech-swift-diarizer", isDirectory: true)
        for path in [
            "config.json",
            "plda.safetensors",
            "embedding.mlmodelc/model.mil",
            "embedding.mlmodelc/weights/weight.bin",
            "segmentation.mlmodelc/model.mil",
            "segmentation.mlmodelc/weights/weight.bin",
        ] {
            let url = speechDir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("model".utf8).write(to: url)
        }
        let argmaxDir = bundledDir.appendingPathComponent("argmax-speakerkit", isDirectory: true)
        for path in [
            "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil",
            "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin",
            "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/model.mil",
            "speaker_segmenter/pyannote-v3/W32A32/SpeakerSegmenter.mlmodelc/weights/weight.bin",
            "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil",
            "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil",
            "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin",
            "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil",
            "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin",
        ] {
            let url = argmaxDir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("model".utf8).write(to: url)
        }

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: bundledDir)
        let status = await manager.status()
        #expect(status.models["speech-swift-diarizer"] == true)
        #expect(status.models["argmax-speakerkit"] == true)
        #expect(status.modelSources["speech-swift-diarizer"] == "bundled")
        #expect(status.modelSources["argmax-speakerkit"] == "bundled")
    }

    @Test("Broken symlinks are rejected by resolveModelDirectory and cleanly overwritten by downloadModel")
    func brokenSymlinksRejectedAndOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-broken-sym-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let modelDir = userDir.appendingPathComponent("qwen-broken", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createSymbolicLink(
            atPath: modelDir.appendingPathComponent("config.json").path,
            withDestinationPath: "../../blobs/missing_config"
        )
        try FileManager.default.createSymbolicLink(
            atPath: modelDir.appendingPathComponent("model.safetensors").path,
            withDestinationPath: "../../blobs/missing_weights"
        )

        let configData = Data("{\"model_type\":\"qwen3_asr\"}".utf8)
        let weightsData = Data("real-weights".utf8)
        let spec = ModelArtifactSpec(
            id: "qwen-broken",
            name: "Qwen Broken",
            downloadURL: URL(string: "https://huggingface.co/org/repo/resolve/main/model.safetensors")!,
            expectedSizeBytes: Int64(configData.count + weightsData.count),
            files: [
                ModelFileArtifact(
                    relativePath: "config.json",
                    downloadURL: URL(string: "https://huggingface.co/org/repo/resolve/main/config.json")!,
                    expectedSizeBytes: Int64(configData.count)
                ),
                ModelFileArtifact(
                    relativePath: "model.safetensors",
                    downloadURL: URL(string: "https://huggingface.co/org/repo/resolve/main/model.safetensors")!,
                    expectedSizeBytes: Int64(weightsData.count)
                ),
            ]
        )

        MockModelURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            let payload = path.hasSuffix("config.json") ? configData : weightsData
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (response, payload)
        }
        defer { MockModelURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let session = URLSession(configuration: config)

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil, specs: [spec], session: session)
        #expect(manager.resolveModelDirectory(for: "qwen-broken") == nil)
        let initialStatus = await manager.status()
        #expect(initialStatus.models["qwen-broken"] == false)

        for try await _ in manager.downloadModel(spec, mirrorBaseURL: "https://hf-mirror.com") {}

        #expect(await manager.isModelReady(spec) == true)
        #expect(try Data(contentsOf: modelDir.appendingPathComponent("config.json")) == configData)
        #expect(try Data(contentsOf: modelDir.appendingPathComponent("model.safetensors")) == weightsData)
    }

    @Test("Importing ForcedAligner into ASR slot is rejected without overwriting existing files")
    func importForcedAlignerIntoASRSlotRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-role-asr-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let alignerSource = root.appendingPathComponent("aligner-src", isDirectory: true)
        let existingASR = userDir.appendingPathComponent("qwen3-asr-1.7b-8bit", isDirectory: true)
        try FileManager.default.createDirectory(at: alignerSource, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: existingASR, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let alignerConfig = """
        {
          "model_type": "qwen3_asr",
          "timestamp_token_id": 151705,
          "thinker_config": {
            "classify_num": 5000
          }
        }
        """
        try Data(alignerConfig.utf8).write(to: alignerSource.appendingPathComponent("config.json"))
        try Data("aligner-weights".utf8).write(to: alignerSource.appendingPathComponent("model.safetensors"))

        let existingMarker = existingASR.appendingPathComponent("sentinel.txt")
        try Data("keep-me".utf8).write(to: existingMarker)

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        do {
            try await manager.importModel(id: "qwen3-asr-1.7b-8bit", from: alignerSource)
            Issue.record("Expected importModel to reject ForcedAligner into ASR slot")
        } catch let error as ModelManagerError {
            guard case .invalidImportSource = error else {
                Issue.record("Unexpected ModelManagerError: \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: existingMarker) == Data("keep-me".utf8))
    }

    @Test("Importing ASR model into ForcedAligner slot is rejected")
    func importASRIntoForcedAlignerSlotRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-role-aligner-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let asrSource = root.appendingPathComponent("asr-src", isDirectory: true)
        try FileManager.default.createDirectory(at: asrSource, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let asrConfig = """
        {
          "model_type": "qwen3_asr",
          "architectures": ["Qwen3ASRForConditionalGeneration"],
          "thinker_config": {
            "model_type": "qwen3_asr_thinker"
          }
        }
        """
        try Data(asrConfig.utf8).write(to: asrSource.appendingPathComponent("config.json"))
        try Data("asr-weights".utf8).write(to: asrSource.appendingPathComponent("model.safetensors"))

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        do {
            try await manager.importModel(id: "qwen3-forced-aligner-0.6b-8bit", from: asrSource)
            Issue.record("Expected importModel to reject ASR into ForcedAligner slot")
        } catch let error as ModelManagerError {
            guard case .invalidImportSource = error else {
                Issue.record("Unexpected ModelManagerError: \(error)")
                return
            }
        }
    }

    @Test("Existing mismatched model directory on disk is rejected by resolveModelDirectory and surfaces validationIssue")
    func existingMismatchedDirectoryOnDiskRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-disk-mismatch-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let asrDir = userDir.appendingPathComponent("qwen3-asr-1.7b-8bit", isDirectory: true)
        try FileManager.default.createDirectory(at: asrDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let alignerConfig = """
        {
          "model_type": "qwen3_asr",
          "timestamp_token_id": 151705,
          "thinker_config": {
            "classify_num": 5000
          }
        }
        """
        try Data(alignerConfig.utf8).write(to: asrDir.appendingPathComponent("config.json"))
        try Data("aligner-weights".utf8).write(to: asrDir.appendingPathComponent("model.safetensors"))

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        #expect(manager.resolveModelDirectory(for: "qwen3-asr-1.7b-8bit") == nil)
        let status = await manager.status()
        #expect(status.models["qwen3-asr-1.7b-8bit"] == false)
        let issue = manager.validationIssue(for: "qwen3-asr-1.7b-8bit")
        #expect(issue != nil)
        #expect(issue?.contains("ForcedAligner") == true)
    }

    @Test("Importing HuggingFace cache root auto-unwraps snapshot and dereferences symlinks")
    func importHuggingFaceCacheRootAutoUnwrapsSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-hf-root-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let hfRepoRoot = root.appendingPathComponent("models--mlx-community--Qwen3-ASR-1.7B-bf16", isDirectory: true)
        let blobsDir = hfRepoRoot.appendingPathComponent("blobs", isDirectory: true)
        let refsDir = hfRepoRoot.appendingPathComponent("refs", isDirectory: true)
        let rev = "e1f6c266914abc5a46e8756e02580f834a6cf8a7"
        let snapshotDir = hfRepoRoot.appendingPathComponent("snapshots/\(rev)", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data(rev.utf8).write(to: refsDir.appendingPathComponent("main"))
        let asrConfig = Data("{\"model_type\":\"qwen3_asr\"}".utf8)
        let weights = Data("real-asr-weights".utf8)
        try asrConfig.write(to: blobsDir.appendingPathComponent("cfgblob"))
        try weights.write(to: blobsDir.appendingPathComponent("wtblob"))

        try FileManager.default.createSymbolicLink(
            atPath: snapshotDir.appendingPathComponent("config.json").path,
            withDestinationPath: "../../blobs/cfgblob"
        )
        try FileManager.default.createSymbolicLink(
            atPath: snapshotDir.appendingPathComponent("model.safetensors").path,
            withDestinationPath: "../../blobs/wtblob"
        )

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        try await manager.importModel(id: "qwen3-asr-1.7b-8bit", from: hfRepoRoot)

        #expect(manager.resolveModelDirectory(for: "qwen3-asr-1.7b-8bit")?.source == .userSupport)
        #expect(manager.validationIssue(for: "qwen3-asr-1.7b-8bit") == nil)
        let importedWeights = userDir.appendingPathComponent("qwen3-asr-1.7b-8bit/model.safetensors")
        let attrs = try FileManager.default.attributesOfItem(atPath: importedWeights.path)
        #expect(attrs[.type] as? FileAttributeType == .typeRegular)
        #expect(try Data(contentsOf: importedWeights) == weights)
    }

    @Test("Download falls back across mirrors, resumes existing .part bytes, and prefers working mirror for subsequent files")
    func downloadFallsBackAcrossMirrorsAndResumesPartialFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-fallback-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let modelDir = userDir.appendingPathComponent("fallback-test", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file1Payload = Data("0123456789abcdef".utf8)
        let file2Payload = Data("second-file-ok".utf8)
        try file1Payload.prefix(6).write(to: modelDir.appendingPathComponent(".first.bin.part"))

        let spec = ModelArtifactSpec(
            id: "fallback-test",
            name: "Fallback Test",
            downloadURL: URL(string: "https://huggingface.co/mlx-community/TestRepo/resolve/main/first.bin")!,
            expectedSizeBytes: Int64(file1Payload.count + file2Payload.count),
            files: [
                ModelFileArtifact(
                    relativePath: "first.bin",
                    downloadURL: URL(string: "https://huggingface.co/mlx-community/TestRepo/resolve/main/first.bin")!,
                    expectedSizeBytes: Int64(file1Payload.count)
                ),
                ModelFileArtifact(
                    relativePath: "second.bin",
                    downloadURL: URL(string: "https://huggingface.co/mlx-community/TestRepo/resolve/main/second.bin")!,
                    expectedSizeBytes: Int64(file2Payload.count)
                ),
            ]
        )

        let requestedURLs = CapturedList<String>()
        let firstRangeHeaders = CapturedList<String>()

        MockModelURLProtocol.handler = { request in
            let urlString = request.url?.absoluteString ?? ""
            requestedURLs.append(urlString)
            let host = request.url?.host ?? ""

            if urlString.hasSuffix("first.bin"), let range = request.value(forHTTPHeaderField: "Range") {
                firstRangeHeaders.append("\(host)|\(range)")
            }

            if host == "www.modelscope.cn" {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 503,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                )!
                return (response, Data())
            }

            if urlString.hasSuffix("first.bin") {
                let remainder = file1Payload.dropFirst(6)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Length": "\(remainder.count)",
                        "Content-Range": "bytes 6-\(file1Payload.count - 1)/\(file1Payload.count)",
                    ]
                )!
                return (response, Data(remainder))
            }

            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(file2Payload.count)"]
            )!
            return (response, file2Payload)
        }
        defer { MockModelURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let session = URLSession(configuration: config)
        let manager = ModelManager(
            modelsDirectory: userDir,
            bundledModelsDirectory: nil,
            specs: [spec],
            session: session,
            retryDelayNanoseconds: 0
        )

        var progressEvents: [ModelDownloadProgress] = []
        for try await event in manager.downloadModel(
            spec,
            mirrorBaseURL: "https://www.modelscope.cn",
            fallbackMirrorBaseURLs: ["https://huggingface.co"]
        ) {
            progressEvents.append(event)
        }

        let urls = requestedURLs.all()
        #expect(urls.contains(where: { $0.contains("www.modelscope.cn/models/mlx-community/TestRepo/resolve/master/first.bin") }))
        #expect(urls.contains(where: { $0.contains("huggingface.co/mlx-community/TestRepo/resolve/main/first.bin") }))
        // Subsequent file should immediately start on the working fallback mirror (no ModelScope retry)
        #expect(!urls.contains(where: { $0.contains("www.modelscope.cn") && $0.hasSuffix("second.bin") }))
        #expect(urls.contains(where: { $0.contains("huggingface.co/mlx-community/TestRepo/resolve/main/second.bin") }))
        #expect(firstRangeHeaders.all().contains("huggingface.co|bytes=6-"))
        #expect(progressEvents.last?.activeSourceName == "Hugging Face")
        #expect(try Data(contentsOf: modelDir.appendingPathComponent("first.bin")) == file1Payload)
        #expect(try Data(contentsOf: modelDir.appendingPathComponent("second.bin")) == file2Payload)
    }

    @Test("Download recovers from HTTP 416 by deleting stale .part file and retrying from byte 0")
    func downloadRecoversFromHTTP416ByResettingPartFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-416-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let modelDir = userDir.appendingPathComponent("range416-test", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let payload = Data("fresh-content".utf8)
        let partURL = modelDir.appendingPathComponent(".weights.bin.part")
        try Data("oversized-corrupt-partial-file-contents".utf8).write(to: partURL)

        let spec = ModelArtifactSpec(
            id: "range416-test",
            name: "Range 416 Test",
            downloadURL: URL(string: "https://huggingface.co/org/repo/resolve/main/weights.bin")!,
            expectedSizeBytes: Int64(payload.count)
        )

        let seenRanges = CapturedList<String>()
        MockModelURLProtocol.handler = { request in
            if let range = request.value(forHTTPHeaderField: "Range") {
                seenRanges.append(range)
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 416,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Range": "bytes */\(payload.count)"]
                )!
                return (response, Data())
            }
            seenRanges.append("NONE")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (response, payload)
        }
        defer { MockModelURLProtocol.handler = nil }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockModelURLProtocol.self]
        let session = URLSession(configuration: config)
        let manager = ModelManager(
            modelsDirectory: userDir,
            bundledModelsDirectory: nil,
            specs: [spec],
            session: session,
            retryDelayNanoseconds: 0
        )

        for try await _ in manager.downloadModel(spec, mirrorBaseURL: "https://huggingface.co") {}

        #expect(seenRanges.all().count == 2)
        #expect(seenRanges.all()[0].hasPrefix("bytes="))
        #expect(seenRanges.all()[1] == "NONE")
        #expect(!FileManager.default.fileExists(atPath: partURL.path))
        #expect(try Data(contentsOf: modelDir.appendingPathComponent("weights.bin")) == payload)
    }

    @Test("detectLocalCachedModels finds ModelScope escaped and HuggingFace snapshot caches and ignores incomplete ones")
    func detectLocalCachedModelsFindsModelScopeEscapedAndHuggingFaceCaches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-mm-detect-\(UUID().uuidString)")
        let userDir = root.appendingPathComponent("user", isDirectory: true)
        let msRoot = root.appendingPathComponent("ms-cache", isDirectory: true)
        let hfRoot = root.appendingPathComponent("hf-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. ModelScope escaped repo name ("." -> "___") for ASR model
        let msASRDir = msRoot.appendingPathComponent("hub/models/mlx-community/Qwen3-ASR-1___7B-8bit", isDirectory: true)
        try FileManager.default.createDirectory(at: msASRDir, withIntermediateDirectories: true)
        let asrConfig = Data("{\"model_type\":\"qwen3_asr\"}".utf8)
        let asrWeights = Data(repeating: 1, count: 128)
        try asrConfig.write(to: msASRDir.appendingPathComponent("config.json"))
        try asrWeights.write(to: msASRDir.appendingPathComponent("model.safetensors"))

        // 2. Incomplete ModelScope cache for ForcedAligner (should be ignored!)
        let msAlignerIncomplete = msRoot.appendingPathComponent("hub/models/mlx-community/Qwen3-ForcedAligner-0___6B-8bit", isDirectory: true)
        try FileManager.default.createDirectory(at: msAlignerIncomplete, withIntermediateDirectories: true)
        let alignerConfig = Data("{\"model_type\":\"qwen3_asr\",\"timestamp_token_id\":151705,\"thinker_config\":{\"classify_num\":5000}}".utf8)
        let alignerWeights = Data(repeating: 2, count: 64)
        try alignerConfig.write(to: msAlignerIncomplete.appendingPathComponent("config.json"))
        try alignerWeights.write(to: msAlignerIncomplete.appendingPathComponent("model.safetensors"))
        try Data("wip".utf8).write(to: msAlignerIncomplete.appendingPathComponent("model.safetensors.incomplete"))

        // 3. Valid HuggingFace snapshot cache for ForcedAligner with symlinked blobs
        let hfRepo = hfRoot.appendingPathComponent("models--mlx-community--Qwen3-ForcedAligner-0.6B-8bit", isDirectory: true)
        let blobsDir = hfRepo.appendingPathComponent("blobs", isDirectory: true)
        let refsDir = hfRepo.appendingPathComponent("refs", isDirectory: true)
        let rev = "abcdef123456"
        let snapDir = hfRepo.appendingPathComponent("snapshots/\(rev)", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: refsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snapDir, withIntermediateDirectories: true)
        try Data(rev.utf8).write(to: refsDir.appendingPathComponent("main"))
        try alignerConfig.write(to: blobsDir.appendingPathComponent("cfg"))
        try alignerWeights.write(to: blobsDir.appendingPathComponent("wt"))
        try FileManager.default.createSymbolicLink(
            atPath: snapDir.appendingPathComponent("config.json").path,
            withDestinationPath: "../../blobs/cfg"
        )
        try FileManager.default.createSymbolicLink(
            atPath: snapDir.appendingPathComponent("model.safetensors").path,
            withDestinationPath: "../../blobs/wt"
        )

        let searchRoots = [
            LocalModelCacheRoot(url: msRoot, sourceLabel: "ModelScope 缓存", layout: .modelScope),
            LocalModelCacheRoot(url: hfRoot, sourceLabel: "Hugging Face 缓存", layout: .huggingFace),
        ]

        let manager = ModelManager(modelsDirectory: userDir, bundledModelsDirectory: nil)
        let detected = await manager.detectMissingLocalCachedModels(searchRoots: searchRoots)

        #expect(detected.count == 2)
        let asrCache = detected["qwen3-asr-1.7b-8bit"]
        #expect(asrCache?.sourceLabel == "ModelScope 缓存")
        #expect(asrCache?.sizeBytes == Int64(asrConfig.count + asrWeights.count))
        #expect(asrCache?.directoryURL.standardizedFileURL == msASRDir.standardizedFileURL)

        let alignerCache = detected["qwen3-forced-aligner-0.6b-8bit"]
        #expect(alignerCache?.sourceLabel == "Hugging Face 缓存")
        #expect(alignerCache?.sizeBytes == Int64(alignerConfig.count + alignerWeights.count))
        #expect(alignerCache?.directoryURL.standardizedFileURL == snapDir.standardizedFileURL)

        // Importing detected caches marks models ready and removes them from missing detection
        try await manager.importModel(id: "qwen3-asr-1.7b-8bit", from: try #require(asrCache?.directoryURL))
        try await manager.importModel(id: "qwen3-forced-aligner-0.6b-8bit", from: try #require(alignerCache?.directoryURL))
        let status = await manager.status()
        #expect(status.models["qwen3-asr-1.7b-8bit"] == true)
        #expect(status.models["qwen3-forced-aligner-0.6b-8bit"] == true)
        let afterImport = await manager.detectMissingLocalCachedModels(searchRoots: searchRoots)
        #expect(afterImport.isEmpty)
    }
}

private final class CapturedList<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    func all() -> [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class CapturedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
