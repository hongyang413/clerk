import ClerkCore
import ClerkWorkerKit
import Darwin
import Foundation
import Testing

private actor MockASRBackend: MlxASRBackend {
    let duration: Double
    let delayNanoseconds: UInt64
    private(set) var unloadCalled = false

    init(duration: Double = 20.0, delayNanoseconds: UInt64 = 0) {
        self.duration = duration
        self.delayNanoseconds = delayNanoseconds
    }

    func load(modelsDirectory: URL, modelID: String, enableForcedAligner: Bool) async throws {}

    func unload() async {
        unloadCalled = true
    }

    func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult {
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return TranscriptResult(
            language: "en",
            duration: duration,
            segments: [
                TranscriptSegment(
                    start: 0.0,
                    end: duration,
                    text: "Hello world",
                    words: [
                        WordTimestamp(word: "Hello", start: 0.0, end: duration / 2.0),
                        WordTimestamp(word: "world", start: duration / 2.0, end: duration),
                    ]
                )
            ]
        )
    }
}

private actor MockDiarizationBackend: SpeechToArgmaxBackend {
    private(set) var callCount = 0

    func diarize(wavURL: URL, options: DiarizationOptions) async throws -> [SpeakerTurn] {
        callCount += 1
        return [
            SpeakerTurn(start: 0.0, end: 10.0, speakerID: "A"),
            SpeakerTurn(start: 10.0, end: 20.0, speakerID: "B"),
        ]
    }
}

@Suite("UnixSocketServer & UnixSocketClient IPC")
struct UnixSocketIPCTests {
    private func makeTempSocketPath() -> String {
        "/tmp/clerk-test-\(UUID().uuidString.prefix(8)).sock"
    }

    @Test("WorkerService defaults to the speech-swift + Argmax diarizer")
    func defaultDiarizationProvider() async {
        let service = WorkerService(
            modelsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("clerk-unused-models"),
            bundledModelsDirectory: nil
        )
        let capabilities = await service.capabilities()
        #expect(capabilities.diarizationProviders.contains("speech-swift-argmax"))
    }

    @Test("End-to-end health, capabilities, models/status, NDJSON job streaming, unload, and shutdown")
    func endToEndIPC() async throws {
        let socketPath = makeTempSocketPath()
        defer { unlink(socketPath) }

        let tempModelsDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempModelsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempModelsDir) }

        let asrBackend = MockASRBackend(duration: 20.0)
        let diarBackend = MockDiarizationBackend()
        let service = WorkerService(
            modelsDirectory: tempModelsDir,
            asrProvider: MlxQwen3ASRProvider(modelsDirectory: tempModelsDir, backend: asrBackend),
            diarizationProvider: SpeechToArgmaxDiarizationProvider(
                modelsDirectory: tempModelsDir,
                bundledModelsDirectory: nil,
                backend: diarBackend
            )
        )

        let shutdownFlag = ShutdownFlag()
        let server = UnixSocketServer(
            socketPath: socketPath,
            handlers: service.makeHandlers(onShutdown: { shutdownFlag.mark() })
        )
        try server.start()
        defer { server.stop() }

        // Verify 0600 permissions on the Unix socket.
        var st = stat()
        #expect(stat(socketPath, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        let client = UnixSocketClient(socketPath: socketPath)

        let health = try await client.health()
        #expect(health.status == "ok")

        let caps = try await client.capabilities()
        #expect(caps.asrProviders.contains("mlx-qwen3-asr"))
        #expect(caps.diarizationProviders.contains("speech-swift-argmax"))

        let modelStatus = try await client.modelStatus()
        #expect(modelStatus.ready == false)

        let request = WorkerJobRequest(jobID: "job_1", wavPath: "/tmp/sample.wav")
        var events: [WorkerJobStreamEvent] = []
        for try await event in client.runJob(request) {
            events.append(event)
        }

        #expect(events.contains { if case .progress(stage: "transcribing", progress: _) = $0 { return true }; return false })
        #expect(events.contains { if case .progress(stage: "diarizing", progress: _) = $0 { return true }; return false })
        #expect(events.contains { if case .progress(stage: "aligning", progress: _) = $0 { return true }; return false })

        guard case let .completed(result)? = events.last else {
            Issue.record("Expected final completed event")
            return
        }
        #expect(result.segments.count == 2)
        #expect(result.segments[0].speaker == "SPEAKER_00")
        #expect(result.segments[1].speaker == "SPEAKER_01")
        #expect(await diarBackend.callCount == 1)

        try await client.unloadModels()
        #expect(await asrBackend.unloadCalled == true)

        try await client.shutdown()
        #expect(shutdownFlag.value == true)
    }

    @Test("Short recording <15s skips diarization over IPC")
    func shortRecordingSkipsDiarization() async throws {
        let socketPath = makeTempSocketPath()
        defer { unlink(socketPath) }

        let tempModelsDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-models-\(UUID().uuidString)")
        let asrBackend = MockASRBackend(duration: 8.0)
        let diarBackend = MockDiarizationBackend()
        let service = WorkerService(
            modelsDirectory: tempModelsDir,
            asrProvider: MlxQwen3ASRProvider(modelsDirectory: tempModelsDir, backend: asrBackend),
            diarizationProvider: SpeechToArgmaxDiarizationProvider(
                modelsDirectory: tempModelsDir,
                bundledModelsDirectory: nil,
                backend: diarBackend
            )
        )

        let server = UnixSocketServer(socketPath: socketPath, handlers: service.makeHandlers(onShutdown: {}))
        try server.start()
        defer { server.stop() }

        let client = UnixSocketClient(socketPath: socketPath)
        let request = WorkerJobRequest(jobID: "job_short", wavPath: "/tmp/short.wav")
        var events: [WorkerJobStreamEvent] = []
        for try await event in client.runJob(request) {
            events.append(event)
        }

        #expect(await diarBackend.callCount == 0)
        guard case let .completed(result)? = events.last else {
            Issue.record("Expected completed event")
            return
        }
        #expect(result.segments.count == 1)
        #expect(result.segments[0].speaker == "A")
    }

    @Test("Job cancellation via /v1/jobs/{id}/cancel stops active job")
    func jobCancellation() async throws {
        let socketPath = makeTempSocketPath()
        defer { unlink(socketPath) }

        let tempModelsDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-models-\(UUID().uuidString)")
        let asrBackend = MockASRBackend(duration: 20.0, delayNanoseconds: 3_000_000_000)
        let service = WorkerService(
            modelsDirectory: tempModelsDir,
            asrProvider: MlxQwen3ASRProvider(modelsDirectory: tempModelsDir, backend: asrBackend),
            diarizationProvider: NullDiarizationProvider()
        )

        let server = UnixSocketServer(socketPath: socketPath, handlers: service.makeHandlers(onShutdown: {}))
        try server.start()
        defer { server.stop() }

        let client = UnixSocketClient(socketPath: socketPath)
        let request = WorkerJobRequest(jobID: "job_cancel", wavPath: "/tmp/slow.wav")

        let jobTask = Task { () -> [WorkerJobStreamEvent] in
            var collected: [WorkerJobStreamEvent] = []
            for try await event in client.runJob(request) {
                collected.append(event)
            }
            return collected
        }

        try await Task.sleep(nanoseconds: 150_000_000)
        try await client.cancelJob(id: "job_cancel")

        let events = try await jobTask.value
        let hasFailed = events.contains {
            if case .failed = $0 { return true }
            return false
        }
        #expect(hasFailed)
    }

    @Test("ModelManager computes and verifies SHA-256")
    func modelManagerSHA256() throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("sha-test-\(UUID().uuidString).bin")
        try Data("clerk-model-bytes".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let hash = try ModelManager.computeSHA256(fileURL: tempFile)
        #expect(try ModelManager.verifySHA256(fileURL: tempFile, expectedHex: hash))
        #expect(try !ModelManager.verifySHA256(fileURL: tempFile, expectedHex: String(repeating: "0", count: 64)))
    }

    @Test("WorkerService writes 01/02/03 debug artifacts when debugOutputDirectory is provided")
    func workerServiceWritesDebugArtifacts() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-worker-debug-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempModelsDir = tempDir.appendingPathComponent("models", isDirectory: true)
        let debugDir = tempDir.appendingPathComponent("debug", isDirectory: true)
        let service = WorkerService(
            modelsDirectory: tempModelsDir,
            asrProvider: MlxQwen3ASRProvider(modelsDirectory: tempModelsDir, backend: MockASRBackend(duration: 20.0)),
            diarizationProvider: SpeechToArgmaxDiarizationProvider(
                modelsDirectory: tempModelsDir,
                bundledModelsDirectory: nil,
                backend: MockDiarizationBackend()
            )
        )

        let request = WorkerJobRequest(
            jobID: "job_debug",
            wavPath: "/tmp/debug.wav",
            debugOutputDirectory: debugDir.path
        )

        var completed: AlignedTranscript?
        for try await event in service.runJob(request) {
            if case let .completed(result) = event {
                completed = result
            }
        }

        #expect(completed != nil)
        #expect(FileManager.default.fileExists(atPath: debugDir.appendingPathComponent("01_asr.log").path))
        #expect(FileManager.default.fileExists(atPath: debugDir.appendingPathComponent("02a_diarization_speech_swift.log").path))
        #expect(FileManager.default.fileExists(atPath: debugDir.appendingPathComponent("02b_diarization_argmax.log").path))
        #expect(FileManager.default.fileExists(atPath: debugDir.appendingPathComponent("03_aligned.log").path))
        let contents = try FileManager.default.contentsOfDirectory(atPath: debugDir.path)
        #expect(contents.allSatisfy { $0.hasSuffix(".log") })
    }

    @Test("MlxQwen3ASRProvider reloads when model or enableForcedAligner changes and reports real loadedModelNames")
    func asrProviderReloadsOnConfigChange() async throws {
        actor TrackingASRBackend: MlxASRBackend {
            var loads: [(modelID: String, aligner: Bool)] = []
            func load(modelsDirectory: URL, modelID: String, enableForcedAligner: Bool) async throws {
                loads.append((modelID: modelID, aligner: enableForcedAligner))
            }
            func unload() async {}
            func transcribe(wavURL: URL, options: ASROptions) async throws -> TranscriptResult {
                TranscriptResult(language: "zh", duration: 10, segments: [])
            }
        }

        let tempModels = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-asr-reload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempModels) }

        let backend = TrackingASRBackend()
        let provider = MlxQwen3ASRProvider(modelsDirectory: tempModels, bundledModelsDirectory: nil, backend: backend)

        #expect(await provider.loadedModelNames().isEmpty)

        _ = try await provider.transcribe(
            wavURL: URL(fileURLWithPath: "/tmp/a.wav"),
            options: ASROptions(provider: "mlx-qwen3-asr", model: "qwen3-asr-0.6b-8bit", language: "zh", enableForcedAligner: false)
        )
        #expect(await provider.loadedModelNames() == ["qwen3-asr-0.6b-8bit"])
        #expect(await backend.loads.count == 1)

        // Same config should NOT reload
        _ = try await provider.transcribe(
            wavURL: URL(fileURLWithPath: "/tmp/a.wav"),
            options: ASROptions(provider: "mlx-qwen3-asr", model: "qwen3-asr-0.6b-8bit", language: "zh", enableForcedAligner: false)
        )
        #expect(await backend.loads.count == 1)

        // Switching enableForcedAligner MUST reload
        _ = try await provider.transcribe(
            wavURL: URL(fileURLWithPath: "/tmp/a.wav"),
            options: ASROptions(provider: "mlx-qwen3-asr", model: "qwen3-asr-0.6b-8bit", language: "zh", enableForcedAligner: true)
        )
        #expect(await backend.loads.count == 2)
        #expect(await provider.loadedModelNames() == ["qwen3-asr-0.6b-8bit", "qwen3-forced-aligner-0.6b-8bit"])

        // Switching model MUST reload
        _ = try await provider.transcribe(
            wavURL: URL(fileURLWithPath: "/tmp/a.wav"),
            options: ASROptions(provider: "mlx-qwen3-asr", model: "qwen3-asr-1.7b-8bit", language: "zh", enableForcedAligner: true)
        )
        #expect(await backend.loads.count == 3)
        #expect(await provider.loadedModelNames() == ["qwen3-asr-1.7b-8bit", "qwen3-forced-aligner-0.6b-8bit"])

        await provider.unload()
        #expect(await provider.loadedModelNames().isEmpty)
    }
}

private final class ShutdownFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func mark() {
        lock.lock()
        _value = true
        lock.unlock()
    }
}
