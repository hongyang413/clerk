import Foundation
import Testing
@testable import ClerkCore

private struct MockAudioNormalizer: AudioNormalizer {
    let duration: Double
    func normalize(sourceURL: URL, outputURL: URL) async throws -> Double {
        try Data("RIFFMOCK".utf8).write(to: outputURL)
        return duration
    }
}

private actor MockWorkerClient: WorkerClientProtocol {
    var lastRequest: WorkerJobRequest?

    func health() async throws -> WorkerHealth {
        WorkerHealth(status: "ok")
    }

    func capabilities() async throws -> WorkerCapabilities {
        WorkerCapabilities(asrProviders: ["mock"], diarizationProviders: ["mock"], alignments: ["timestamp_overlap"], supportedQuantizations: ["8bit"])
    }

    func modelStatus() async throws -> WorkerModelStatus {
        WorkerModelStatus(ready: true, models: ["mock": true])
    }

    nonisolated func runJob(_ request: WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                await self.recordRequest(request)
                continuation.yield(.progress(stage: "transcribing", progress: 0.4))
                if request.diarization.enabled {
                    continuation.yield(.progress(stage: "diarizing", progress: 0.7))
                }
                continuation.yield(.progress(stage: "aligning", progress: 0.95))
                let transcript = AlignedTranscript(
                    audio: URL(fileURLWithPath: request.wavPath).lastPathComponent,
                    duration: 10.0,
                    language: "zh",
                    segments: [SpeakerSegment(start: 0, end: 5, speaker: "A", text: "你好世界")]
                )
                continuation.yield(.completed(result: transcript))
                continuation.finish()
            }
        }
    }

    private func recordRequest(_ request: WorkerJobRequest) {
        lastRequest = request
    }

    func cancelJob(id: String) async throws {}
    func unloadModels() async throws {}
    func shutdown() async throws {}
}

private struct MockPostProcessor: PostProcessor {
    let id = "mock_post_processor"
    func process(transcript: AlignedTranscript, context: RecordingContext) async throws -> MeetingArtifact {
        MeetingArtifact(
            recordingID: context.recordingID,
            title: context.sourceTitle ?? "Mock Title",
            category: .personalNote,
            recordedAt: context.recordedAt,
            duration: context.duration,
            summary: "Summary",
            actionItems: [],
            decisions: [],
            keyTopics: ["Test"],
            cleanedTranscript: transcript.segments,
            rawTranscript: transcript.segments
        )
    }
}

private actor MockArchiveTarget: ArchiveTarget {
    let id: String
    let displayName: String
    var shouldFail: Bool
    var callCount = 0

    init(id: String, displayName: String, shouldFail: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.shouldFail = shouldFail
    }

    func setShouldFail(_ fail: Bool) {
        shouldFail = fail
    }

    func validateConfig() async throws {}

    func archive(artifact: MeetingArtifact) async throws -> ArchiveRecord {
        callCount += 1
        if shouldFail {
            throw NSError(domain: "MockArchive", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated archive failure"])
        }
        return ArchiveRecord(targetID: id, title: artifact.title, location: "/tmp/\(id)/\(artifact.recordingID).md", externalID: "ext_\(id)")
    }
}

private actor MockNotifier: Notifier {
    let id = "mock_notifier"
    let displayName = "Mock Notifier"
    var notifiedArchives: [ArchiveRecord] = []

    func validateConfig() async throws {}

    func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
        notifiedArchives = archives
    }

    func sendTest() async throws {}
}

@Suite("PipelineCoordinator Tests")
struct PipelineCoordinatorTests {
    @Test("Runs full pipeline and skips diarization for <15s recordings")
    func fullPipelineShortRecording() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-pipeline-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("sample.m4a")
        try Data("audio".utf8).write(to: sourceFile)

        let dbURL = tempDir.appendingPathComponent("clerk.db")
        let stateStore = try SQLiteStateStore(databaseURL: dbURL)
        let worker = MockWorkerClient()
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local")
        let notifier = MockNotifier()

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 10.0),
            workerClient: worker,
            postProcessor: MockPostProcessor(),
            archiveTargets: [localArchive],
            notifiers: [notifier],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let stream = await coordinator.progressStream()
        let collector = Task { () -> [RecordingStatus] in
            var statuses: [RecordingStatus] = []
            for await snap in stream {
                statuses.append(snap.status)
                if snap.status == .done || snap.status == .failed {
                    break
                }
            }
            return statuses
        }

        let audio = DiscoveredAudio(
            sourceID: "vm-short",
            fileURL: sourceFile,
            title: "Quick Note",
            recordedAt: Date(),
            contentHash: "hash_short"
        )
        let enqueued = try await coordinator.enqueue(audio)
        #expect(enqueued != nil)

        let statuses = await collector.value
        #expect(statuses.contains(.discovered))
        #expect(statuses.contains(.stabilizing))
        #expect(statuses.contains(.queued))
        #expect(statuses.contains(.decoding))
        #expect(statuses.contains(.transcribing))
        #expect(statuses.contains(.aligning))
        #expect(statuses.contains(.summarizing))
        #expect(statuses.contains(.archiving))
        #expect(statuses.contains(.notifying))
        #expect(statuses.last == .done)

        // < 15s should disable diarization in worker request
        let req = await worker.lastRequest
        #expect(req?.diarization.enabled == false)

        // Staging WAV should be cleaned up
        let stagingFiles = try FileManager.default.contentsOfDirectory(atPath: tempDir.appendingPathComponent("staging").path)
        #expect(stagingFiles.isEmpty)

        let record = try await stateStore.recording(id: enqueued!.id)
        #expect(record?.status == .done)
        #expect(record?.localMarkdownPath == "/tmp/local_markdown/\(enqueued!.id).md")
    }

    @Test("Partial archive failure records failed channel and retries only failed channel")
    func partialArchiveFailureAndRetry() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-pipeline-retry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("meeting.m4a")
        try Data("audio".utf8).write(to: sourceFile)

        let dbURL = tempDir.appendingPathComponent("clerk.db")
        let stateStore = try SQLiteStateStore(databaseURL: dbURL)
        let worker = MockWorkerClient()
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local", shouldFail: false)
        let feishuArchive = MockArchiveTarget(id: "feishu_doc", displayName: "Feishu", shouldFail: true)
        let notifier = MockNotifier()

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 45.0),
            workerClient: worker,
            postProcessor: MockPostProcessor(),
            archiveTargets: [localArchive, feishuArchive],
            notifiers: [notifier],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-long",
            fileURL: sourceFile,
            title: "Team Sync",
            recordedAt: Date(),
            contentHash: "hash_long"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        let failedRec = try await stateStore.recording(id: rec.id)
        #expect(failedRec?.status == .failed)
        #expect(failedRec?.errorStage == "archiving")
        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 1)

        // Fix Feishu and requeue
        await feishuArchive.setShouldFail(false)
        try await coordinator.requeue(recordingID: rec.id)
        await coordinator.drainQueue()

        let doneRec = try await stateStore.recording(id: rec.id)
        #expect(doneRec?.status == .done)
        // Local archive already succeeded, so it should NOT be called a second time
        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 2)
    }
}
