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
    var runCount = 0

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
        runCount += 1
    }

    func cancelJob(id: String) async throws {}
    func unloadModels() async throws {}
    func shutdown() async throws {}
}

private actor MockPostProcessor: PostProcessor {
    let id = "mock_post_processor"
    var callCount = 0
    func process(transcript: AlignedTranscript, context: RecordingContext) async throws -> MeetingArtifact {
        callCount += 1
        return MeetingArtifact(
            recordingID: context.recordingID,
            title: context.sourceTitle ?? "Mock Title",
            category: .personalNote,
            recordedAt: context.recordedAt,
            duration: context.duration,
            summary: "Summary \(callCount)",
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
    let requiresAISummary: Bool
    var shouldFail: Bool
    var callCount = 0

    init(id: String, displayName: String, requiresAISummary: Bool = false, shouldFail: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.requiresAISummary = requiresAISummary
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
    var callCount = 0
    var notifiedArchives: [ArchiveRecord] = []

    func validateConfig() async throws {}

    func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
        callCount += 1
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

    @Test("resummarize reuses transcript, updates local only, and skips remote push")
    func resummarizeReusesTranscriptAndSkipsRemotePush() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-resum-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("meeting.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let worker = MockWorkerClient()
        let postProcessor = MockPostProcessor()
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local")
        let feishuArchive = MockArchiveTarget(id: "feishu_doc", displayName: "Feishu")
        let notifier = MockNotifier()

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 30.0),
            workerClient: worker,
            postProcessor: postProcessor,
            archiveTargets: [localArchive, feishuArchive],
            notifiers: [notifier],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-resum",
            fileURL: sourceFile,
            title: "Weekly Sync",
            recordedAt: Date(),
            contentHash: "hash_resum"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        #expect(await worker.runCount == 1)
        #expect(await postProcessor.callCount == 1)
        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 1)
        #expect(await notifier.callCount == 1)

        // Manual resummarize: reuse transcript, re-run AI, update local only, skip Feishu/notifier
        try await coordinator.resummarize(recordingID: rec.id)
        await coordinator.drainQueue()

        let doneRec = try await stateStore.recording(id: rec.id)
        #expect(doneRec?.status == .done)
        #expect(await worker.runCount == 1)
        #expect(await postProcessor.callCount == 2)
        #expect(await localArchive.callCount == 2)
        #expect(await feishuArchive.callCount == 1)
        #expect(await notifier.callCount == 1)

        // Manual repush: skip worker/AI/local, force remote archive & notifier
        try await coordinator.repush(recordingID: rec.id)
        await coordinator.drainQueue()

        let repushedRec = try await stateStore.recording(id: rec.id)
        #expect(repushedRec?.status == .done)
        #expect(await worker.runCount == 1)
        #expect(await postProcessor.callCount == 2)
        #expect(await localArchive.callCount == 2)
        #expect(await feishuArchive.callCount == 2)
        #expect(await notifier.callCount == 2)
    }

    @Test("Cancelling a re-run restores previous done status; isCancellableStage excludes archive/notify")
    func cancelRestoresPreviousStatusAndStageRules() async throws {
        #expect(PipelineCoordinator.isCancellableStage(.decoding))
        #expect(PipelineCoordinator.isCancellableStage(.transcribing))
        #expect(PipelineCoordinator.isCancellableStage(.diarizing))
        #expect(PipelineCoordinator.isCancellableStage(.aligning))
        #expect(PipelineCoordinator.isCancellableStage(.summarizing))
        #expect(!PipelineCoordinator.isCancellableStage(.archiving))
        #expect(!PipelineCoordinator.isCancellableStage(.notifying))
        #expect(!PipelineCoordinator.isCancellableStage(.done))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("clerk-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("note.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 10.0),
            workerClient: MockWorkerClient(),
            postProcessor: MockPostProcessor(),
            archiveTargets: [MockArchiveTarget(id: "local_markdown", displayName: "Local")],
            notifiers: [],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-cancel",
            fileURL: sourceFile,
            title: "Cancel Test",
            recordedAt: Date(),
            contentHash: "hash_cancel"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()
        #expect((try await stateStore.recording(id: rec.id))?.status == .done)

        // Queue resummarize and immediately cancel before drain completes
        try await coordinator.resummarize(recordingID: rec.id)
        let cancelled = await coordinator.cancelRecording(id: rec.id)
        #expect(cancelled)
        await coordinator.drainQueue()

        let restored = try await stateStore.recording(id: rec.id)
        #expect(restored?.status == .done)
    }

    @Test("Debug logs are preserved under _debug when post-processing fails")
    func preservesDebugLogsOnFailure() async throws {
        struct FailingDebugPostProcessor: PostProcessor {
            let id = "failing_debug"
            func process(transcript: AlignedTranscript, context: RecordingContext) async throws -> MeetingArtifact {
                if let debugPath = context.debugOutputDirectory {
                    let dir = URL(fileURLWithPath: debugPath, isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try "debug io".write(
                        to: dir.appendingPathComponent("05_local_agent_io.log"),
                        atomically: true,
                        encoding: .utf8
                    )
                }
                throw LocalAgentError.timedOut(seconds: 600)
            }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-pipeline-debug-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("meeting.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)
        let archiveDir = tempDir.appendingPathComponent("archive", isDirectory: true)
        let stagingDir = tempDir.appendingPathComponent("staging", isDirectory: true)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        var mutableConfig = ClerkConfig()
        mutableConfig.debugModeEnabled = true
        mutableConfig.localArchiveDirectory = archiveDir.path
        let config = mutableConfig

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { config },
            normalizer: MockAudioNormalizer(duration: 12.0),
            workerClient: MockWorkerClient(),
            postProcessor: FailingDebugPostProcessor(),
            archiveTargets: [MockArchiveTarget(id: "local_markdown", displayName: "Local")],
            notifiers: [],
            stagingDirectory: stagingDir,
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-debug-fail",
            fileURL: sourceFile,
            title: "Debug Fail Test",
            recordedAt: Date(),
            contentHash: "hash_debug_fail"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        let failedRec = try await stateStore.recording(id: rec.id)
        #expect(failedRec?.status == .failed)
        let stagingEntries = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(stagingEntries.isEmpty)

        let debugRoot = archiveDir.appendingPathComponent("_debug", isDirectory: true)
        let failedFolders = try FileManager.default.contentsOfDirectory(atPath: debugRoot.path)
        #expect(failedFolders.count == 1)
        #expect(failedFolders[0].hasPrefix("\(rec.id)-") && failedFolders[0].hasSuffix("-failed"))
        let savedLog = debugRoot.appendingPathComponent(failedFolders[0]).appendingPathComponent("05_local_agent_io.log")
        #expect(try String(contentsOf: savedLog, encoding: .utf8) == "debug io")
    }

    @Test("Skips local_directory_export on local-only recording without failing")
    func skipsLocalDirectoryExportWhenNoAISummary() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-local-dir-skip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("local_only.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local")
        let localDirExport = MockArchiveTarget(id: LocalDirectoryArchive.channelID, displayName: "本地目录")

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 12.0),
            workerClient: MockWorkerClient(),
            postProcessor: PassthroughPostProcessor(),
            archiveTargets: [localArchive, localDirExport],
            notifiers: [],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-local-only-skip",
            fileURL: sourceFile,
            title: "Local Only",
            recordedAt: Date(),
            contentHash: "hash_local_only_skip"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        let doneRec = try await stateStore.recording(id: rec.id)
        #expect(doneRec?.status == .done)
        #expect(await localArchive.callCount == 1)
        #expect(await localDirExport.callCount == 0)
        let deliveries = try await stateStore.deliveries(forRecordingID: rec.id)
        #expect(!deliveries.contains(where: { $0.channelID == LocalDirectoryArchive.channelID }))
    }

    @Test("Targeted repush triggers only selected provider channels")
    func targetedRepushTriggersOnlySelectedProvider() async throws {
        struct TargetedNotifier: Notifier {
            let id: String
            let displayName: String
            let onNotify: @Sendable () async -> Void
            func validateConfig() async throws {}
            func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
                await onNotify()
            }
            func sendTest() async throws {}
        }

        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-targeted-repush-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("sync.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local")
        let feishuArchive = MockArchiveTarget(id: "feishu_doc", displayName: "Feishu")
        let localDirExport = MockArchiveTarget(id: LocalDirectoryArchive.channelID, displayName: "本地目录")
        let feishuNotifierCounter = Counter()
        let feishuNotifier = TargetedNotifier(
            id: "feishu_bot_card",
            displayName: "飞书消息",
            onNotify: { await feishuNotifierCounter.inc() }
        )

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 20.0),
            workerClient: MockWorkerClient(),
            postProcessor: MockPostProcessor(),
            archiveTargets: [localArchive, feishuArchive, localDirExport],
            notifiers: [feishuNotifier],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-targeted-repush",
            fileURL: sourceFile,
            title: "Targeted Sync",
            recordedAt: Date(),
            contentHash: "hash_targeted_repush"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 1)
        #expect(await localDirExport.callCount == 1)
        #expect(await feishuNotifierCounter.count == 1)

        try await coordinator.repush(recordingID: rec.id, providers: [.localDirectory])
        await coordinator.drainQueue()

        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 1)
        #expect(await localDirExport.callCount == 2)
        #expect(await feishuNotifierCounter.count == 1)

        try await coordinator.repush(recordingID: rec.id, providers: [.feishu])
        await coordinator.drainQueue()

        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 2)
        #expect(await localDirExport.callCount == 2)
        #expect(await feishuNotifierCounter.count == 2)
    }

    @Test("Skips Feishu doc and bot card on local-only recording without failing")
    func skipsFeishuTargetsWhenNoAISummary() async throws {
        struct RecordingNotifier: Notifier {
            let id: String
            let displayName: String
            let onNotify: @Sendable () async -> Void
            func validateConfig() async throws {}
            func notify(artifact: MeetingArtifact, archives: [ArchiveRecord]) async throws {
                await onNotify()
            }
            func sendTest() async throws {}
        }
        actor Counter {
            var count = 0
            func inc() { count += 1 }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-feishu-skip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFile = tempDir.appendingPathComponent("local_only.m4a")
        try Data("AUDIO".utf8).write(to: sourceFile)

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let localArchive = MockArchiveTarget(id: "local_markdown", displayName: "Local")
        let feishuArchive = MockArchiveTarget(id: "feishu_doc", displayName: "Feishu", requiresAISummary: true)
        let localDirExport = MockArchiveTarget(id: LocalDirectoryArchive.channelID, displayName: "本地目录", requiresAISummary: true)
        let notifierCount = Counter()
        let feishuNotifier = RecordingNotifier(
            id: "feishu_bot_card",
            displayName: "飞书消息",
            onNotify: { await notifierCount.inc() }
        )

        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 12.0),
            workerClient: MockWorkerClient(),
            postProcessor: PassthroughPostProcessor(),
            archiveTargets: [localArchive, feishuArchive, localDirExport],
            notifiers: [feishuNotifier],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let audio = DiscoveredAudio(
            sourceID: "vm-feishu-skip",
            fileURL: sourceFile,
            title: "Local Only Feishu Skip",
            recordedAt: Date(),
            contentHash: "hash_feishu_skip"
        )
        let rec = try await coordinator.enqueue(audio)!
        await coordinator.drainQueue()

        let doneRec = try await stateStore.recording(id: rec.id)
        #expect(doneRec?.status == .done)
        #expect(await localArchive.callCount == 1)
        #expect(await feishuArchive.callCount == 0)
        #expect(await localDirExport.callCount == 0)
        #expect(await notifierCount.count == 0)
    }

    @Test("initializeDeferredBaseline ignores historical recordings and enqueues post-cutoff recordings")
    func initializeDeferredBaselineSplitsByCutoff() async throws {
        struct StaticAudioSource: AudioSource {
            let id = "static_test"
            let items: [DiscoveredAudio]
            func startWatching(onEvent: @escaping @Sendable (AudioSourceEvent) -> Void) async throws {}
            func stopWatching() async {}
            func scanSnapshot() async throws -> [DiscoveredAudio] { items }
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-deferred-baseline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let oldFile = tempDir.appendingPathComponent("old.m4a")
        let newFile = tempDir.appendingPathComponent("new.m4a")
        try Data("OLD".utf8).write(to: oldFile)
        try Data("NEW".utf8).write(to: newFile)

        let cutoff = Date(timeIntervalSince1970: 1_765_000_000)
        let oldAudio = DiscoveredAudio(
            sourceID: "vm-old",
            fileURL: oldFile,
            title: "Old Recording",
            recordedAt: cutoff.addingTimeInterval(-3600),
            contentHash: "hash_old"
        )
        let newAudio = DiscoveredAudio(
            sourceID: "vm-new",
            fileURL: newFile,
            title: "New Recording",
            recordedAt: cutoff.addingTimeInterval(60),
            contentHash: "hash_new"
        )

        let stateStore = try SQLiteStateStore(databaseURL: tempDir.appendingPathComponent("state.sqlite"))
        let coordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { ClerkConfig() },
            normalizer: MockAudioNormalizer(duration: 12.0),
            workerClient: MockWorkerClient(),
            postProcessor: PassthroughPostProcessor(),
            archiveTargets: [MockArchiveTarget(id: "local_markdown", displayName: "Local")],
            notifiers: [],
            stagingDirectory: tempDir.appendingPathComponent("staging"),
            artifactsDirectory: tempDir.appendingPathComponent("artifacts")
        )

        let result = try await coordinator.initializeDeferredBaseline(
            using: StaticAudioSource(items: [oldAudio, newAudio]),
            cutoffDate: cutoff
        )
        await coordinator.drainQueue()

        #expect(result.ignoredCount == 1)
        #expect(result.enqueuedCount == 1)
        #expect(try await stateStore.hasInitializedBaseline() == true)

        let oldRec = try await stateStore.findRecording(sourcePath: oldFile.path, contentHash: "hash_old")
        let newRec = try await stateStore.findRecording(sourcePath: newFile.path, contentHash: "hash_new")
        #expect(oldRec?.status == .ignoredExisting)
        #expect(newRec?.status == .done)
    }
}
