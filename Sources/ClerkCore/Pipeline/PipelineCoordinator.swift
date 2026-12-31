import Foundation

public enum PipelineError: Error, LocalizedError, Sendable {
    case missingSourceFile(String)
    case workerFailed(stage: String?, message: String)
    case workerCompletedWithoutResult
    case artifactNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .missingSourceFile(path):
            return "Source audio file not found: \(path)"
        case let .workerFailed(stage, message):
            return "Worker failed at \(stage ?? "unknown"): \(message)"
        case .workerCompletedWithoutResult:
            return "Worker stream ended without a completed transcript."
        case let .artifactNotFound(id):
            return "Artifact not found for recording: \(id)"
        }
    }
}

public actor PipelineCoordinator {
    private struct QueuedJob: Sendable {
        let recordingID: String
        let mode: RequeueMode
        let preRunStatus: RecordingStatus
        let preRunErrorStage: String?
        let preRunErrorMessage: String?
        let targetPushProviders: Set<PushProvider>?
    }

    private let stateStore: SQLiteStateStore
    private let configProvider: @Sendable () async throws -> ClerkConfig
    private let normalizer: any AudioNormalizer
    private let workerClient: any WorkerClientProtocol
    private let postProcessor: any PostProcessor
    private let archiveTargets: [any ArchiveTarget]
    private let notifiers: [any Notifier]
    private let stagingDirectory: URL
    private let artifactsDirectory: URL
    private let stabilizer: (@Sendable (URL) async throws -> Void)?
    private let onActiveCountChanged: (@Sendable (Int) async -> Void)?

    private var queue: [QueuedJob] = []
    private var drainTask: Task<Void, Never>?
    private var activeJob: QueuedJob?
    private var activeJobTask: Task<Void, Never>?
    private var activeStage: RecordingStatus = .queued
    private var cancelledRecordingIDs: Set<String> = []
    private var activeCount = 0
    private var continuations: [UUID: AsyncStream<PipelineProgressSnapshot>.Continuation] = [:]

    public static func isCancellableStage(_ status: RecordingStatus) -> Bool {
        switch status {
        case .discovered, .stabilizing, .queued, .decoding, .transcribing, .diarizing, .aligning, .summarizing:
            return true
        case .ignoredExisting, .hidden, .archiving, .notifying, .done, .failed, .cancelled:
            return false
        }
    }

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(
        stateStore: SQLiteStateStore,
        configProvider: @escaping @Sendable () async throws -> ClerkConfig,
        normalizer: any AudioNormalizer,
        workerClient: any WorkerClientProtocol,
        postProcessor: any PostProcessor,
        archiveTargets: [any ArchiveTarget],
        notifiers: [any Notifier],
        stagingDirectory: URL = ClerkPaths.defaultStagingDirectory,
        artifactsDirectory: URL = ClerkPaths.defaultArtifactsDirectory,
        stabilizer: (@Sendable (URL) async throws -> Void)? = nil,
        onActiveCountChanged: (@Sendable (Int) async -> Void)? = nil
    ) {
        self.stateStore = stateStore
        self.configProvider = configProvider
        self.normalizer = normalizer
        self.workerClient = workerClient
        self.postProcessor = postProcessor
        self.archiveTargets = archiveTargets
        self.notifiers = notifiers
        self.stagingDirectory = stagingDirectory
        self.artifactsDirectory = artifactsDirectory
        self.stabilizer = stabilizer
        self.onActiveCountChanged = onActiveCountChanged
    }

    public func progressStream() -> AsyncStream<PipelineProgressSnapshot> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeContinuation(id)
                }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func publish(_ snapshot: PipelineProgressSnapshot) {
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
    }

    // MARK: - Baseline & Enqueue

    @discardableResult
    public func initializeBaseline(using source: any AudioSource) async throws -> Int {
        if try await stateStore.hasInitializedBaseline() {
            return 0
        }
        let existing = try await source.scanSnapshot()
        let count = try await stateStore.recordBaselineIgnored(existing)
        try await stateStore.markBaselineInitialized()
        return count
    }

    @discardableResult
    public func initializeDeferredBaseline(
        using source: any AudioSource,
        cutoffDate: Date
    ) async throws -> (ignoredCount: Int, enqueuedCount: Int) {
        let existing = try await source.scanSnapshot()
        let active = existing.filter { !$0.isDeleted }
        let historical = active.filter { $0.recordedAt < cutoffDate }
        let recent = active.filter { $0.recordedAt >= cutoffDate }

        let ignoredCount = try await stateStore.recordBaselineIgnored(historical)
        try await stateStore.markBaselineInitialized()

        var enqueuedCount = 0
        for audio in recent {
            if (try await enqueue(audio)) != nil {
                enqueuedCount += 1
            }
        }
        return (ignoredCount, enqueuedCount)
    }

    @discardableResult
    public func enqueue(_ audio: DiscoveredAudio) async throws -> RecordingRecord? {
        guard !audio.isDeleted else { return nil }
        let config = try await configProvider()
        let (record, isNew) = try await stateStore.registerDiscovered(
            audio,
            initialStatus: .discovered,
            reprocessOnHashChange: config.reprocessOnHashChange
        )
        guard isNew else { return nil }

        let title = record.title ?? audio.fileURL.deletingPathExtension().lastPathComponent
        publish(PipelineProgressSnapshot(
            recordingID: record.id,
            title: title,
            status: .discovered,
            stageProgress: 0.0
        ))

        try await transition(recordID: record.id, title: title, to: .stabilizing, progress: 0.05)
        do {
            let sourceURL = URL(fileURLWithPath: record.sourcePath)
            if let stabilizer {
                try await stabilizer(sourceURL)
            } else {
                guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                    throw PipelineError.missingSourceFile(sourceURL.path)
                }
            }
        } catch {
            try await markFailed(recordID: record.id, title: title, stage: .stabilizing, error: error)
            return try await stateStore.recording(id: record.id)
        }

        try await transition(recordID: record.id, title: title, to: .queued, progress: 0.1)
        enqueueJob(QueuedJob(
            recordingID: record.id,
            mode: .resume,
            preRunStatus: .discovered,
            preRunErrorStage: nil,
            preRunErrorMessage: nil,
            targetPushProviders: nil
        ))
        return try await stateStore.recording(id: record.id)
    }

    public func requeue(recordingID: String, forceFresh: Bool = false) async throws {
        try await requeue(recordingID: recordingID, mode: forceFresh ? .fullFresh : .resume)
    }

    public func requeue(
        recordingID: String,
        mode: RequeueMode,
        targetPushProviders: Set<PushProvider>? = nil
    ) async throws {
        guard let existing = try await stateStore.recording(id: recordingID) else {
            throw PipelineError.artifactNotFound(recordingID)
        }
        cancelledRecordingIDs.remove(recordingID)
        let preRunStatus = existing.status
        let preRunErrorStage = existing.errorStage
        let preRunErrorMessage = existing.errorMessage

        try await stateStore.updateStatus(
            recordingID: recordingID,
            status: .queued,
            errorStage: nil,
            errorMessage: nil
        )
        let title = existing.title ?? URL(fileURLWithPath: existing.sourcePath).deletingPathExtension().lastPathComponent
        publish(PipelineProgressSnapshot(
            recordingID: existing.id,
            title: title,
            status: .queued,
            stageProgress: 0.1
        ))
        enqueueJob(QueuedJob(
            recordingID: existing.id,
            mode: mode,
            preRunStatus: preRunStatus,
            preRunErrorStage: preRunErrorStage,
            preRunErrorMessage: preRunErrorMessage,
            targetPushProviders: targetPushProviders
        ))
    }

    public func resummarize(recordingID: String) async throws {
        try await requeue(recordingID: recordingID, mode: .resummarize)
    }

    public func repush(recordingID: String, providers: Set<PushProvider>? = nil) async throws {
        try await requeue(recordingID: recordingID, mode: .pushOnly, targetPushProviders: providers)
    }

    @discardableResult
    public func cancelRecording(id: String) async -> Bool {
        if let queuedIndex = queue.firstIndex(where: { $0.recordingID == id }) {
            let job = queue.remove(at: queuedIndex)
            let record = try? await stateStore.recording(id: id)
            let title = record?.title ?? record.map { URL(fileURLWithPath: $0.sourcePath).deletingPathExtension().lastPathComponent } ?? id
            await finalizeCancelled(job: job, title: title)
            return true
        }

        guard let current = activeJob, current.recordingID == id else {
            return false
        }
        guard Self.isCancellableStage(activeStage) else {
            return false
        }

        cancelledRecordingIDs.insert(id)
        let stage = activeStage
        let task = activeJobTask
        task?.cancel()

        if stage == .transcribing || stage == .diarizing || stage == .aligning {
            let client = workerClient
            Task {
                try? await client.cancelJob(id: id)
                await client.forceStop()
            }
        }
        return true
    }

    public func recoverAndStart() async throws {
        let recovered = try await stateStore.recoverInFlightRecordings()
        for record in recovered {
            enqueueJob(QueuedJob(
                recordingID: record.id,
                mode: .resume,
                preRunStatus: .failed,
                preRunErrorStage: nil,
                preRunErrorMessage: nil,
                targetPushProviders: nil
            ))
        }
    }

    private func enqueueJob(_ job: QueuedJob) {
        if let idx = queue.firstIndex(where: { $0.recordingID == job.recordingID }) {
            queue[idx] = job
            return
        }
        if activeJob?.recordingID == job.recordingID {
            return
        }
        queue.append(job)
        if drainTask == nil {
            drainTask = Task {
                await self.runDrainLoop()
            }
        }
    }

    public func drainQueue() async {
        if let existing = drainTask {
            await existing.value
            return
        }
        guard !queue.isEmpty else { return }
        let task = Task {
            await self.runDrainLoop()
        }
        drainTask = task
        await task.value
    }

    private func runDrainLoop() async {
        defer { drainTask = nil }
        while !queue.isEmpty {
            let job = queue.removeFirst()
            activeJob = job
            activeStage = .queued
            await updateActiveCount(1)
            let task = Task {
                await self.processRecording(job: job)
            }
            activeJobTask = task
            await task.value
            activeJobTask = nil
            activeJob = nil
            cancelledRecordingIDs.remove(job.recordingID)
            await updateActiveCount(0)
        }
    }

    private func updateActiveCount(_ count: Int) async {
        activeCount = count
        await onActiveCountChanged?(activeCount)
    }

    // MARK: - Pipeline Execution

    private func processRecording(job: QueuedJob) async {
        let id = job.recordingID
        let mode = job.mode
        guard var record = try? await stateStore.recording(id: id) else { return }
        let displayTitle = record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
        let config: ClerkConfig
        do {
            config = try await configProvider()
        } catch {
            try? await markFailed(recordID: id, title: displayTitle, stage: .queued, error: error)
            return
        }

        if isCancelled(id) {
            await finalizeCancelled(job: job, title: displayTitle)
            return
        }

        var currentStage: RecordingStatus = .decoding
        activeStage = .queued
        let fileManager = FileManager.default
        let archiveRoot = Self.resolvedArchiveRoot(config: config)
        let runID = String(UUID().uuidString.prefix(8))
        let runStagingURL = stagingDirectory.appendingPathComponent("\(id)-\(runID)", isDirectory: true)
        try? fileManager.createDirectory(at: runStagingURL, withIntermediateDirectories: true)

        let stagingDebugDirectoryURL: URL? = config.debugModeEnabled
            ? runStagingURL.appendingPathComponent("debug", isDirectory: true)
            : nil
        if let stagingDebugDirectoryURL {
            try? fileManager.createDirectory(at: stagingDebugDirectoryURL, withIntermediateDirectories: true)
        }

        defer {
            try? fileManager.removeItem(at: runStagingURL)
        }

        do {
            if mode == .pushOnly {
                guard let existingArtifactPath = record.artifactJSONPath,
                      fileManager.fileExists(atPath: existingArtifactPath) else {
                    throw PipelineError.artifactNotFound(id)
                }
                let data = try Data(contentsOf: URL(fileURLWithPath: existingArtifactPath))
                let artifact = try decoder.decode(MeetingArtifact.self, from: data)

                var archiveRecords: [ArchiveRecord] = []
                let existingDeliveries = (try? await stateStore.deliveries(forRecordingID: id)) ?? []
                if let localExisting = existingDeliveries.first(where: {
                    $0.channelType == .archive && $0.channelID == "local_markdown" && $0.status == .success
                }), let location = localExisting.externalURL {
                    archiveRecords.append(ArchiveRecord(
                        targetID: "local_markdown",
                        title: artifact.title,
                        location: location,
                        externalID: localExisting.externalID
                    ))
                } else if let mdPath = record.localMarkdownPath, !mdPath.isEmpty {
                    archiveRecords.append(ArchiveRecord(
                        targetID: "local_markdown",
                        title: artifact.title,
                        location: mdPath
                    ))
                }

                let targetProviders = job.targetPushProviders
                let onlyArchiveIDs: Set<String>?
                let onlyNotifierIDs: Set<String>?
                if let targetProviders {
                    var archiveIDs: Set<String> = []
                    var notifierIDs: Set<String> = []
                    if targetProviders.contains(.feishu) {
                        archiveIDs.insert("feishu_doc")
                        notifierIDs.insert("feishu_bot_card")
                    }
                    if targetProviders.contains(.localDirectory) {
                        archiveIDs.insert(LocalDirectoryArchive.channelID)
                    }
                    onlyArchiveIDs = archiveIDs
                    onlyNotifierIDs = notifierIDs

                    if !artifact.hasAISummary {
                        if targetProviders == [.localDirectory] {
                            throw IntegrationError.invalidConfiguration("该录音暂无 AI 会议总结，请先完成 AI 总结后再导出到本地目录")
                        }
                        if targetProviders == [.feishu] {
                            throw IntegrationError.invalidConfiguration("该录音暂无 AI 会议总结，请先完成 AI 总结后再推送到飞书")
                        }
                    }
                } else {
                    onlyArchiveIDs = nil
                    onlyNotifierIDs = nil
                }

                currentStage = .archiving
                activeStage = .archiving
                try await transition(recordID: id, title: artifact.title, to: .archiving, progress: 0.85)
                let (remoteArchives, archiveFailure) = await runArchives(
                    recordingID: id,
                    artifact: artifact,
                    previousLocalMarkdownPath: record.localMarkdownPath,
                    currentWorkspaceDirectoryURL: nil,
                    forceAll: true,
                    onlyChannelIDs: onlyArchiveIDs,
                    excludeChannelIDs: ["local_markdown"],
                    skipRequiresAISummaryTargetsWhenMissing: targetProviders == nil || targetProviders!.count > 1
                )
                archiveRecords.append(contentsOf: remoteArchives)

                let notifyFailure: Error?
                if let onlyNotifierIDs, onlyNotifierIDs.isEmpty {
                    notifyFailure = nil
                } else {
                    currentStage = .notifying
                    activeStage = .notifying
                    try await transition(recordID: id, title: artifact.title, to: .notifying, progress: 0.92)
                    notifyFailure = await runNotifiers(
                        recordingID: id,
                        artifact: artifact,
                        archives: archiveRecords,
                        forceAll: true,
                        onlyChannelIDs: onlyNotifierIDs
                    )
                }

                if let archiveFailure {
                    try await markFailed(recordID: id, title: artifact.title, stage: .archiving, error: archiveFailure)
                    return
                }
                if let notifyFailure {
                    try await markFailed(recordID: id, title: artifact.title, stage: .notifying, error: notifyFailure)
                    return
                }

                let notice: PipelineNoticeKind
                if let targetProviders {
                    notice = .repushedProviders(PushProvider.allCases.filter { targetProviders.contains($0) })
                } else {
                    notice = .repushed
                }
                try await transition(
                    recordID: id,
                    title: artifact.title,
                    to: .done,
                    progress: 1.0,
                    notice: notice
                )
                return
            }

            let alignedTranscript: AlignedTranscript
            let canReuseTranscript = mode != .fullFresh
            if canReuseTranscript,
               let existingTranscriptPath = record.transcriptJSONPath,
               fileManager.fileExists(atPath: existingTranscriptPath) {
                let data = try Data(contentsOf: URL(fileURLWithPath: existingTranscriptPath))
                alignedTranscript = try decoder.decode(AlignedTranscript.self, from: data)
            } else {
                // 1. Decoding (into isolated run staging directory)
                currentStage = .decoding
                activeStage = .decoding
                try await transition(recordID: id, title: displayTitle, to: .decoding, progress: 0.15, incrementAttempt: true)
                let sourceURL = URL(fileURLWithPath: record.sourcePath)
                guard fileManager.fileExists(atPath: sourceURL.path) else {
                    throw PipelineError.missingSourceFile(sourceURL.path)
                }
                let wavURL = runStagingURL.appendingPathComponent("\(id).wav")

                let duration = try await normalizer.normalize(sourceURL: sourceURL, outputURL: wavURL)
                try checkCancelled(id)
                try await stateStore.updateMetadata(recordingID: id, durationSeconds: duration)
                record = try await stateStore.recording(id: id) ?? record

                // 2. Worker: Transcribing + Diarizing + Aligning
                currentStage = .transcribing
                activeStage = .transcribing
                try await transition(recordID: id, title: displayTitle, to: .transcribing, progress: 0.25)

                let shouldDiarize = config.diarizationEnabled &&
                    duration >= config.shortRecordingDiarizationThresholdSeconds

                let request = WorkerJobRequest(
                    jobID: id,
                    wavPath: wavURL.path,
                    asr: WorkerASRConfig(
                        provider: config.asrProvider,
                        model: config.asrModel,
                        language: config.asrLanguage,
                        enableForcedAligner: config.enableForcedAligner
                    ),
                    diarization: WorkerDiarizationConfig(
                        provider: config.diarizationProvider,
                        enabled: shouldDiarize,
                        minDurationSeconds: config.shortRecordingDiarizationThresholdSeconds
                    ),
                    alignment: "timestamp_overlap",
                    debugOutputDirectory: stagingDebugDirectoryURL?.path
                )

                var completedTranscript: AlignedTranscript?
                for try await event in workerClient.runJob(request) {
                    try checkCancelled(id)
                    switch event {
                    case let .progress(stage, progress):
                        let mappedStatus = mapWorkerStage(stage)
                        currentStage = mappedStatus
                        activeStage = mappedStatus
                        try await transition(
                            recordID: id,
                            title: displayTitle,
                            to: mappedStatus,
                            progress: 0.25 + progress * 0.45
                        )
                    case let .completed(result):
                        completedTranscript = result
                    case let .failed(stage, message):
                        if isCancelled(id) {
                            throw CancellationError()
                        }
                        throw PipelineError.workerFailed(stage: stage, message: message)
                    }
                }

                try checkCancelled(id)
                guard let transcript = completedTranscript else {
                    throw PipelineError.workerCompletedWithoutResult
                }
                alignedTranscript = transcript

                // Atomically commit transcript.json so even if user cancels during AI summary, local ASR work is preserved
                let stagedTranscriptURL = runStagingURL.appendingPathComponent("transcript.json")
                try encoder.encode(alignedTranscript).write(to: stagedTranscriptURL, options: .atomic)
                try fileManager.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
                let finalTranscriptURL = artifactsDirectory.appendingPathComponent("\(id).transcript.json")
                if fileManager.fileExists(atPath: finalTranscriptURL.path) {
                    try fileManager.removeItem(at: finalTranscriptURL)
                }
                try fileManager.moveItem(at: stagedTranscriptURL, to: finalTranscriptURL)
                try await stateStore.updateMetadata(recordingID: id, transcriptJSONPath: finalTranscriptURL.path)
            }

            try checkCancelled(id)

            // 3. Summarizing
            let previousLocalMarkdownPath = record.localMarkdownPath
            let canReuseArtifact = (mode == .resume)
            let artifact: MeetingArtifact
            let didRegenerateArtifact: Bool
            if canReuseArtifact,
               let existingArtifactPath = record.artifactJSONPath,
               fileManager.fileExists(atPath: existingArtifactPath) {
                let data = try Data(contentsOf: URL(fileURLWithPath: existingArtifactPath))
                artifact = try decoder.decode(MeetingArtifact.self, from: data)
                didRegenerateArtifact = false
                if record.summaryTitle != artifact.title {
                    try? await stateStore.updateMetadata(recordingID: id, summaryTitle: artifact.title)
                }
            } else {
                currentStage = .summarizing
                activeStage = .summarizing
                try await transition(recordID: id, title: displayTitle, to: .summarizing, progress: 0.75)

                let context = RecordingContext(
                    recordingID: id,
                    sourceTitle: record.title,
                    recordedAt: record.recordedAt,
                    duration: alignedTranscript.duration,
                    sourceID: record.sourceID,
                    debugOutputDirectory: stagingDebugDirectoryURL?.path
                )
                artifact = try await postProcessor.process(transcript: alignedTranscript, context: context)
                try checkCancelled(id)
                didRegenerateArtifact = true

                // Stage artifact.json first
                let stagedArtifactURL = runStagingURL.appendingPathComponent("artifact.json")
                try encoder.encode(artifact).write(to: stagedArtifactURL, options: .atomic)

                if let stagingDebugDirectoryURL {
                    try? fileManager.createDirectory(at: stagingDebugDirectoryURL, withIntermediateDirectories: true)
                    try? Self.formatFinalArtifactDebugLog(artifact).write(
                        to: stagingDebugDirectoryURL.appendingPathComponent("06_final_artifact.log"),
                        atomically: true,
                        encoding: .utf8
                    )
                }

                // Atomic commit of artifact.json
                try fileManager.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
                let finalArtifactURL = artifactsDirectory.appendingPathComponent("\(id).artifact.json")
                if fileManager.fileExists(atPath: finalArtifactURL.path) {
                    try? fileManager.removeItem(at: finalArtifactURL)
                }
                try fileManager.moveItem(at: stagedArtifactURL, to: finalArtifactURL)

                let updatedTitle: String? = RecordingTitleHelper.isMachineGeneratedTitle(record.title)
                    ? artifact.title
                    : nil
                try await stateStore.updateMetadata(
                    recordingID: id,
                    title: updatedTitle,
                    summaryTitle: artifact.title,
                    durationSeconds: artifact.duration,
                    artifactJSONPath: finalArtifactURL.path
                )
            }

            // Prepare final workspace directory only after cancel-free commit point
            let preferredTitle = RecordingTitleHelper.preferredArchiveTitle(
                summaryTitle: artifact.title,
                sourceTitle: artifact.sourceTitle,
                recordedAt: artifact.recordedAt
            )
            let finalWorkspaceURL = LocalMarkdownArchive.workspaceDirectoryURL(
                baseDirectory: archiveRoot,
                archiveTitle: preferredTitle,
                recordedAt: artifact.recordedAt
            )
            try? fileManager.createDirectory(at: finalWorkspaceURL, withIntermediateDirectories: true)

            // Copy original audio file into the recording workspace if not already present
            let sourceURL = URL(fileURLWithPath: record.sourcePath)
            if fileManager.fileExists(atPath: sourceURL.path) {
                let sourceExt = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
                let sourceBase = LocalMarkdownArchive.sanitizeFilename(
                    RecordingTitleHelper.preferredFileBaseName(sourceTitle: record.title, fallbackTitle: displayTitle),
                    maxLength: 60
                )
                let copiedAudioURL = finalWorkspaceURL.appendingPathComponent("\(sourceBase).\(sourceExt)")
                if !fileManager.fileExists(atPath: copiedAudioURL.path) {
                    try? fileManager.copyItem(at: sourceURL, to: copiedAudioURL)
                }
            }

            // If there was an existing workspace with a different name, move/merge debug & audio cleanly
            if let existingPath = previousLocalMarkdownPath,
               let oldWorkspace = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: existingPath),
               oldWorkspace.standardizedFileURL.path != finalWorkspaceURL.standardizedFileURL.path,
               fileManager.fileExists(atPath: oldWorkspace.path) {
                Self.moveOrMergeWorkspace(from: oldWorkspace, to: finalWorkspaceURL)
            }

            // Move staged debug logs into final workspace debug folder
            if let stagingDebugDirectoryURL, fileManager.fileExists(atPath: stagingDebugDirectoryURL.path) {
                let finalDebugURL = finalWorkspaceURL.appendingPathComponent("debug", isDirectory: true)
                Self.moveOrMergeWorkspace(from: stagingDebugDirectoryURL, to: finalDebugURL)
            }

            // 4. Archiving
            currentStage = .archiving
            activeStage = .archiving
            try await transition(recordID: id, title: artifact.title, to: .archiving, progress: 0.85)

            if mode == .resummarize {
                let (_, archiveFailure) = await runArchives(
                    recordingID: id,
                    artifact: artifact,
                    previousLocalMarkdownPath: previousLocalMarkdownPath,
                    currentWorkspaceDirectoryURL: finalWorkspaceURL,
                    forceAll: true,
                    onlyChannelIDs: ["local_markdown"]
                )
                if let archiveFailure {
                    try await markFailed(recordID: id, title: artifact.title, stage: .archiving, error: archiveFailure)
                    return
                }
                try await transition(
                    recordID: id,
                    title: artifact.title,
                    to: .done,
                    progress: 1.0,
                    notice: .resummarizedLocalOnly
                )
                return
            }

            let forceRemoteDeliveries = (mode == .fullFresh) || didRegenerateArtifact && (mode == .fullFresh)
            let (archiveRecords, archiveFailure) = await runArchives(
                recordingID: id,
                artifact: artifact,
                previousLocalMarkdownPath: previousLocalMarkdownPath,
                currentWorkspaceDirectoryURL: finalWorkspaceURL,
                forceAll: forceRemoteDeliveries
            )

            // 5. Notifying (independent per-channel deliveries)
            currentStage = .notifying
            activeStage = .notifying
            try await transition(recordID: id, title: artifact.title, to: .notifying, progress: 0.92)
            let notifyFailure = await runNotifiers(
                recordingID: id,
                artifact: artifact,
                archives: archiveRecords,
                forceAll: forceRemoteDeliveries
            )

            if let archiveFailure {
                try await markFailed(recordID: id, title: artifact.title, stage: .archiving, error: archiveFailure)
                return
            }
            if let notifyFailure {
                try await markFailed(recordID: id, title: artifact.title, stage: .notifying, error: notifyFailure)
                return
            }

            try await transition(recordID: id, title: artifact.title, to: .done, progress: 1.0)
        } catch is CancellationError {
            await finalizeCancelled(job: job, title: displayTitle)
        } catch {
            if isCancelled(id) {
                await finalizeCancelled(job: job, title: displayTitle)
            } else {
                if let stagingDebugDirectoryURL,
                   fileManager.fileExists(atPath: stagingDebugDirectoryURL.path),
                   let entries = try? fileManager.contentsOfDirectory(atPath: stagingDebugDirectoryURL.path),
                   !entries.isEmpty {
                    let failedDebugURL = archiveRoot
                        .appendingPathComponent("_debug", isDirectory: true)
                        .appendingPathComponent("\(id)-\(runID)-failed", isDirectory: true)
                    Self.moveOrMergeWorkspace(from: stagingDebugDirectoryURL, to: failedDebugURL)
                }
                try? await markFailed(recordID: id, title: displayTitle, stage: currentStage, error: error)
            }
        }
    }

    private func isCancelled(_ recordingID: String) -> Bool {
        Task.isCancelled || cancelledRecordingIDs.contains(recordingID)
    }

    private func checkCancelled(_ recordingID: String) throws {
        if isCancelled(recordingID) {
            throw CancellationError()
        }
    }

    private func finalizeCancelled(job: QueuedJob, title: String) async {
        let id = job.recordingID
        if job.preRunStatus == .done {
            try? await stateStore.updateStatus(
                recordingID: id,
                status: .done,
                errorStage: nil,
                errorMessage: nil
            )
            publish(PipelineProgressSnapshot(
                recordingID: id,
                title: title,
                status: .done,
                stageProgress: 1.0,
                notice: .restoredPrevious
            ))
        } else if job.preRunStatus == .failed {
            try? await stateStore.updateStatus(
                recordingID: id,
                status: .failed,
                errorStage: job.preRunErrorStage,
                errorMessage: job.preRunErrorMessage
            )
            publish(PipelineProgressSnapshot(
                recordingID: id,
                title: title,
                status: .failed,
                stageProgress: 0,
                message: job.preRunErrorMessage,
                failedStage: job.preRunErrorStage.flatMap(RecordingStatus.init(rawValue:))
            ))
        } else {
            try? await stateStore.updateStatus(
                recordingID: id,
                status: .cancelled,
                errorStage: nil,
                errorMessage: nil
            )
            publish(PipelineProgressSnapshot(
                recordingID: id,
                title: title,
                status: .cancelled,
                stageProgress: 0
            ))
        }
    }

    private func runArchives(
        recordingID: String,
        artifact: MeetingArtifact,
        previousLocalMarkdownPath: String?,
        currentWorkspaceDirectoryURL: URL?,
        forceAll: Bool = false,
        onlyChannelIDs: Set<String>? = nil,
        excludeChannelIDs: Set<String> = [],
        skipRequiresAISummaryTargetsWhenMissing: Bool = true
    ) async -> (records: [ArchiveRecord], firstError: Error?) {
        let existingDeliveries = (try? await stateStore.deliveries(forRecordingID: recordingID)) ?? []
        var archiveRecords: [ArchiveRecord] = []
        var firstError: Error?

        for target in archiveTargets {
            if let onlyChannelIDs, !onlyChannelIDs.contains(target.id) {
                continue
            }
            if excludeChannelIDs.contains(target.id) {
                continue
            }
            if skipRequiresAISummaryTargetsWhenMissing,
               (target.requiresAISummary || target.id == LocalDirectoryArchive.channelID),
               !artifact.hasAISummary {
                continue
            }
            if !forceAll,
               let existing = existingDeliveries.first(where: {
                   $0.channelType == .archive && $0.channelID == target.id && $0.status == .success
               }), let location = existing.externalURL {
                archiveRecords.append(ArchiveRecord(
                    targetID: target.id,
                    title: artifact.title,
                    location: location,
                    externalID: existing.externalID
                ))
                continue
            }

            do {
                let record = try await target.archive(artifact: artifact)
                archiveRecords.append(record)
                _ = try? await stateStore.upsertDelivery(
                    recordingID: recordingID,
                    channelType: .archive,
                    channelID: target.id,
                    status: .success,
                    externalID: record.externalID,
                    externalURL: record.location,
                    lastError: nil,
                    incrementAttempt: true
                )
                if target.id == "local_markdown" {
                    if let previous = previousLocalMarkdownPath,
                       !previous.isEmpty,
                       previous != record.location {
                        let newWorkspacePath = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: record.location)?.standardizedFileURL.path
                            ?? currentWorkspaceDirectoryURL?.standardizedFileURL.path
                        if let oldWorkspace = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: previous),
                           oldWorkspace.standardizedFileURL.path != newWorkspacePath,
                           FileManager.default.fileExists(atPath: oldWorkspace.path) {
                            try? FileManager.default.trashItem(at: oldWorkspace, resultingItemURL: nil)
                        } else if FileManager.default.fileExists(atPath: previous) {
                            try? FileManager.default.trashItem(at: URL(fileURLWithPath: previous), resultingItemURL: nil)
                        }
                    }
                    try? await stateStore.updateMetadata(recordingID: recordingID, localMarkdownPath: record.location)
                }
            } catch {
                if firstError == nil { firstError = error }
                _ = try? await stateStore.upsertDelivery(
                    recordingID: recordingID,
                    channelType: .archive,
                    channelID: target.id,
                    status: .failed,
                    lastError: error.localizedDescription,
                    incrementAttempt: true
                )
            }
        }
        return (archiveRecords, firstError)
    }

    private func runNotifiers(
        recordingID: String,
        artifact: MeetingArtifact,
        archives: [ArchiveRecord],
        forceAll: Bool = false,
        onlyChannelIDs: Set<String>? = nil
    ) async -> Error? {
        let existingDeliveries = (try? await stateStore.deliveries(forRecordingID: recordingID)) ?? []
        var firstError: Error?

        for notifier in notifiers {
            if let onlyChannelIDs, !onlyChannelIDs.contains(notifier.id) {
                continue
            }
            if notifier.id == "feishu_bot_card",
               !artifact.hasAISummary,
               !archives.contains(where: { $0.targetID == "feishu_doc" }) {
                continue
            }
            if !forceAll,
               existingDeliveries.contains(where: {
                   $0.channelType == .notifier && $0.channelID == notifier.id && $0.status == .success
               }) {
                continue
            }

            do {
                try await notifier.notify(artifact: artifact, archives: archives)
                _ = try? await stateStore.upsertDelivery(
                    recordingID: recordingID,
                    channelType: .notifier,
                    channelID: notifier.id,
                    status: .success,
                    lastError: nil,
                    incrementAttempt: true
                )
            } catch {
                if firstError == nil { firstError = error }
                _ = try? await stateStore.upsertDelivery(
                    recordingID: recordingID,
                    channelType: .notifier,
                    channelID: notifier.id,
                    status: .failed,
                    lastError: error.localizedDescription,
                    incrementAttempt: true
                )
            }
        }
        return firstError
    }

    private func transition(
        recordID: String,
        title: String,
        to status: RecordingStatus,
        progress: Double,
        incrementAttempt: Bool = false,
        notice: PipelineNoticeKind? = nil
    ) async throws {
        try await stateStore.updateStatus(
            recordingID: recordID,
            status: status,
            errorStage: nil,
            errorMessage: nil,
            incrementAttempt: incrementAttempt
        )
        publish(PipelineProgressSnapshot(
            recordingID: recordID,
            title: title,
            status: status,
            stageProgress: progress,
            notice: notice
        ))
    }

    private func markFailed(
        recordID: String,
        title: String,
        stage: RecordingStatus,
        error: Error
    ) async throws {
        let message = error.localizedDescription
        try await stateStore.updateStatus(
            recordingID: recordID,
            status: .failed,
            errorStage: stage.rawValue,
            errorMessage: message
        )
        publish(PipelineProgressSnapshot(
            recordingID: recordID,
            title: title,
            status: .failed,
            stageProgress: 0,
            message: message,
            failedStage: stage
        ))
    }

    public static func resolvedArchiveRoot(config: ClerkConfig) -> URL {
        let expandedArchive = (config.localArchiveDirectory as NSString).expandingTildeInPath
        return URL(
            fileURLWithPath: expandedArchive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ClerkPaths.defaultArchiveDirectory.path
                : expandedArchive,
            isDirectory: true
        )
    }

    public static func makeInitialWorkspaceDirectoryURL(
        config: ClerkConfig,
        record: RecordingRecord,
        fallbackTitle: String
    ) -> URL {
        if let mdPath = record.localMarkdownPath,
           !mdPath.isEmpty,
           let existingWorkspace = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: mdPath),
           FileManager.default.fileExists(atPath: existingWorkspace.path) {
            return existingWorkspace
        }
        let baseArchive = resolvedArchiveRoot(config: config)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        let monthFolder = formatter.string(from: record.recordedAt)
        let rawName = RecordingTitleHelper.preferredFileBaseName(
            sourceTitle: record.title,
            fallbackTitle: fallbackTitle
        )
        let sanitized = LocalMarkdownArchive.sanitizeFilename(rawName, maxLength: 60)
        let shortID = String(record.id.prefix(8))
        return baseArchive
            .appendingPathComponent(monthFolder, isDirectory: true)
            .appendingPathComponent("\(sanitized) (\(shortID))", isDirectory: true)
    }

    public static func makeDebugDirectoryURL(
        config: ClerkConfig,
        record: RecordingRecord,
        fallbackTitle: String
    ) -> URL {
        let workspace = makeInitialWorkspaceDirectoryURL(config: config, record: record, fallbackTitle: fallbackTitle)
        return workspace.appendingPathComponent("debug", isDirectory: true)
    }

    public static func makeLegacyDebugDirectoryURL(
        config: ClerkConfig,
        record: RecordingRecord,
        fallbackTitle: String
    ) -> URL {
        let baseArchive = resolvedArchiveRoot(config: config)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        let monthFolder = formatter.string(from: record.recordedAt)
        let rawName = RecordingTitleHelper.preferredFileBaseName(
            sourceTitle: record.title,
            fallbackTitle: fallbackTitle
        )
        let sanitized = LocalMarkdownArchive.sanitizeFilename(rawName, maxLength: 60)
        let shortID = String(record.id.prefix(8))
        return baseArchive
            .appendingPathComponent("_debug", isDirectory: true)
            .appendingPathComponent(monthFolder, isDirectory: true)
            .appendingPathComponent("\(sanitized) (\(shortID))", isDirectory: true)
    }

    private static func moveOrMergeWorkspace(from source: URL, to destination: URL) {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)

        if !fm.fileExists(atPath: destination.path) {
            do {
                try fm.moveItem(at: source, to: destination)
                return
            } catch {
                try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            }
        }

        if let items = try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            for item in items {
                let target = destination.appendingPathComponent(item.lastPathComponent)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue,
                   fm.fileExists(atPath: target.path) {
                    moveOrMergeWorkspace(from: item, to: target)
                } else {
                    if fm.fileExists(atPath: target.path) {
                        try? fm.removeItem(at: target)
                    }
                    try? fm.moveItem(at: item, to: target)
                }
            }
        }
        try? fm.removeItem(at: source)
    }

    public static func formatFinalArtifactDebugLog(_ artifact: MeetingArtifact) -> String {
        let formatter = ISO8601DateFormatter()
        let totalSeconds = max(0, Int(artifact.duration))
        let durationText = String(format: "%02d:%02d:%02d", totalSeconds / 3600, (totalSeconds % 3600) / 60, totalSeconds % 60)

        var lines: [String] = [
            "=== 06 最终归档产物摘要日志 ===",
            "标题: \(artifact.title)",
            "原始录音名: \(artifact.sourceTitle ?? "-")",
            "分类: \(artifact.category.rawValue)",
            "录制时间: \(formatter.string(from: artifact.recordedAt))",
            "时长: \(durationText) (\(String(format: "%.1f", artifact.duration))s)",
            "清洗后对话段数: \(artifact.cleanedTranscript.count)",
            "原始对话段数: \(artifact.rawTranscript.count)",
            "整理章节数: \(artifact.organizedSections.count)",
            "",
            "--- 摘要 ---",
            artifact.summary,
        ]

        if !artifact.speakerProfiles.isEmpty {
            lines.append("")
            lines.append("--- 说话人档案 (\(artifact.speakerProfiles.count)) ---")
            for profile in artifact.speakerProfiles {
                lines.append("- \(profile.id) -> \(profile.inferredName): \(profile.roleDescription)")
            }
        }

        if !artifact.keyTopics.isEmpty {
            lines.append("")
            lines.append("--- 核心议题 (\(artifact.keyTopics.count)) ---")
            for topic in artifact.keyTopics {
                lines.append("- \(topic)")
            }
        }

        if !artifact.decisions.isEmpty {
            lines.append("")
            lines.append("--- 决策结论 (\(artifact.decisions.count)) ---")
            for decision in artifact.decisions {
                lines.append("- \(decision)")
            }
        }

        if !artifact.actionItems.isEmpty {
            lines.append("")
            lines.append("--- 待办事项 (\(artifact.actionItems.count)) ---")
            for item in artifact.actionItems {
                let owner = item.owner.map { " [@\($0)]" } ?? ""
                let due = item.due.map { " (截止: \($0))" } ?? ""
                lines.append("- \(item.description)\(owner)\(due)")
            }
        }

        if !artifact.organizedSections.isEmpty {
            lines.append("")
            lines.append("--- 整理章节 (\(artifact.organizedSections.count)) ---")
            for section in artifact.organizedSections {
                let range = section.timeRange.map { " (\($0))" } ?? ""
                lines.append("- \(section.title)\(range): \(section.turns.count) 轮对话")
            }
        }

        if let notes = artifact.correctionNotes, !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
            lines.append("--- 术语/纠错说明 ---")
            lines.append(notes)
        }

        return lines.joined(separator: "\n")
    }

    private func mapWorkerStage(_ stage: String) -> RecordingStatus {
        switch stage {
        case "diarizing": return .diarizing
        case "aligning": return .aligning
        default: return .transcribing
        }
    }
}
