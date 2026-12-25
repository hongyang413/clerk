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

    private var queue: [String] = []
    private var drainTask: Task<Void, Never>?
    private var activeCount = 0
    private var continuations: [UUID: AsyncStream<PipelineProgressSnapshot>.Continuation] = [:]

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
        enqueueID(record.id)
        return try await stateStore.recording(id: record.id)
    }

    public func requeue(recordingID: String, forceFresh: Bool = false) async throws {
        let record = try await stateStore.requeueRecording(id: recordingID, forceFresh: forceFresh)
        let title = record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
        publish(PipelineProgressSnapshot(
            recordingID: record.id,
            title: title,
            status: .queued,
            stageProgress: 0.1
        ))
        enqueueID(record.id)
    }

    public func recoverAndStart() async throws {
        let recovered = try await stateStore.recoverInFlightRecordings()
        for record in recovered {
            enqueueID(record.id)
        }
    }

    private func enqueueID(_ id: String) {
        guard !queue.contains(id) else { return }
        queue.append(id)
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
            let recordingID = queue.removeFirst()
            await updateActiveCount(1)
            await processRecording(id: recordingID)
            await updateActiveCount(0)
        }
    }

    private func updateActiveCount(_ count: Int) async {
        activeCount = count
        await onActiveCountChanged?(activeCount)
    }

    // MARK: - Pipeline Execution

    private func processRecording(id: String) async {
        guard var record = try? await stateStore.recording(id: id) else { return }
        let displayTitle = record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
        let config: ClerkConfig
        do {
            config = try await configProvider()
        } catch {
            try? await markFailed(recordID: id, title: displayTitle, stage: .queued, error: error)
            return
        }

        var currentStage: RecordingStatus = .decoding
        var stagingWAVURL: URL?
        let fileManager = FileManager.default
        let archiveRoot = Self.resolvedArchiveRoot(config: config)
        var workspaceDirectoryURL = Self.makeInitialWorkspaceDirectoryURL(
            config: config,
            record: record,
            fallbackTitle: displayTitle
        )
        try? fileManager.createDirectory(at: workspaceDirectoryURL, withIntermediateDirectories: true)

        // Copy original audio file into the recording workspace (never move or alter Voice Memos source)
        let sourceURL = URL(fileURLWithPath: record.sourcePath)
        if fileManager.fileExists(atPath: sourceURL.path) {
            let sourceExt = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension
            let sourceBase = LocalMarkdownArchive.sanitizeFilename(
                RecordingTitleHelper.preferredFileBaseName(sourceTitle: record.title, fallbackTitle: displayTitle),
                maxLength: 60
            )
            let copiedAudioURL = workspaceDirectoryURL.appendingPathComponent("\(sourceBase).\(sourceExt)")
            if !fileManager.fileExists(atPath: copiedAudioURL.path) {
                try? fileManager.copyItem(at: sourceURL, to: copiedAudioURL)
            }
        }

        var debugDirectoryURL: URL? = config.debugModeEnabled
            ? workspaceDirectoryURL.appendingPathComponent("debug", isDirectory: true)
            : nil
        if let debugDirectoryURL {
            try? fileManager.createDirectory(at: debugDirectoryURL, withIntermediateDirectories: true)
        }

        defer {
            if let wav = stagingWAVURL {
                try? FileManager.default.removeItem(at: wav)
            }
        }

        do {
            let alignedTranscript: AlignedTranscript
            if let existingTranscriptPath = record.transcriptJSONPath,
               FileManager.default.fileExists(atPath: existingTranscriptPath) {
                let data = try Data(contentsOf: URL(fileURLWithPath: existingTranscriptPath))
                alignedTranscript = try decoder.decode(AlignedTranscript.self, from: data)
            } else {
                // 1. Decoding
                currentStage = .decoding
                try await transition(recordID: id, title: displayTitle, to: .decoding, progress: 0.15, incrementAttempt: true)
                let sourceURL = URL(fileURLWithPath: record.sourcePath)
                guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                    throw PipelineError.missingSourceFile(sourceURL.path)
                }
                try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                let wavURL = stagingDirectory.appendingPathComponent("\(id).wav")
                stagingWAVURL = wavURL

                let duration = try await normalizer.normalize(sourceURL: sourceURL, outputURL: wavURL)
                try await stateStore.updateMetadata(recordingID: id, durationSeconds: duration)
                record = try await stateStore.recording(id: id) ?? record

                // 2. Worker: Transcribing + Diarizing + Aligning
                currentStage = .transcribing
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
                    debugOutputDirectory: debugDirectoryURL?.path
                )

                var completedTranscript: AlignedTranscript?
                for try await event in workerClient.runJob(request) {
                    switch event {
                    case let .progress(stage, progress):
                        let mappedStatus = mapWorkerStage(stage)
                        currentStage = mappedStatus
                        try await transition(
                            recordID: id,
                            title: displayTitle,
                            to: mappedStatus,
                            progress: 0.25 + progress * 0.45
                        )
                    case let .completed(result):
                        completedTranscript = result
                    case let .failed(stage, message):
                        throw PipelineError.workerFailed(stage: stage, message: message)
                    }
                }

                guard let transcript = completedTranscript else {
                    throw PipelineError.workerCompletedWithoutResult
                }
                alignedTranscript = transcript

                try FileManager.default.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
                let transcriptURL = artifactsDirectory.appendingPathComponent("\(id).transcript.json")
                try encoder.encode(alignedTranscript).write(to: transcriptURL, options: .atomic)
                try await stateStore.updateMetadata(recordingID: id, transcriptJSONPath: transcriptURL.path)
            }

            // 3. Summarizing
            let previousLocalMarkdownPath = record.localMarkdownPath
            let artifact: MeetingArtifact
            if let existingArtifactPath = record.artifactJSONPath,
               FileManager.default.fileExists(atPath: existingArtifactPath) {
                let data = try Data(contentsOf: URL(fileURLWithPath: existingArtifactPath))
                artifact = try decoder.decode(MeetingArtifact.self, from: data)
                if record.summaryTitle != artifact.title {
                    try? await stateStore.updateMetadata(recordingID: id, summaryTitle: artifact.title)
                }
            } else {
                currentStage = .summarizing
                try await transition(recordID: id, title: displayTitle, to: .summarizing, progress: 0.75)

                let context = RecordingContext(
                    recordingID: id,
                    sourceTitle: record.title,
                    recordedAt: record.recordedAt,
                    duration: alignedTranscript.duration,
                    sourceID: record.sourceID,
                    debugOutputDirectory: debugDirectoryURL?.path
                )
                artifact = try await postProcessor.process(transcript: alignedTranscript, context: context)

                try FileManager.default.createDirectory(at: artifactsDirectory, withIntermediateDirectories: true)
                let artifactURL = artifactsDirectory.appendingPathComponent("\(id).artifact.json")
                try encoder.encode(artifact).write(to: artifactURL, options: .atomic)

                // Promote workspace directory to final summary-title folder before writing final logs & archives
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
                if workspaceDirectoryURL.standardizedFileURL.path != finalWorkspaceURL.standardizedFileURL.path {
                    Self.moveOrMergeWorkspace(from: workspaceDirectoryURL, to: finalWorkspaceURL)
                    workspaceDirectoryURL = finalWorkspaceURL
                    if config.debugModeEnabled {
                        debugDirectoryURL = finalWorkspaceURL.appendingPathComponent("debug", isDirectory: true)
                    }
                }

                if let debugDirectoryURL {
                    try? fileManager.createDirectory(at: debugDirectoryURL, withIntermediateDirectories: true)
                    try? Self.formatFinalArtifactDebugLog(artifact).write(
                        to: debugDirectoryURL.appendingPathComponent("06_final_artifact.log"),
                        atomically: true,
                        encoding: .utf8
                    )
                }
                let updatedTitle: String? = RecordingTitleHelper.isMachineGeneratedTitle(record.title)
                    ? artifact.title
                    : nil
                try await stateStore.updateMetadata(
                    recordingID: id,
                    title: updatedTitle,
                    summaryTitle: artifact.title,
                    durationSeconds: artifact.duration,
                    artifactJSONPath: artifactURL.path
                )
            }

            // 4. Archiving (independent per-channel deliveries)
            currentStage = .archiving
            try await transition(recordID: id, title: artifact.title, to: .archiving, progress: 0.85)
            let (archiveRecords, archiveFailure) = await runArchives(
                recordingID: id,
                artifact: artifact,
                previousLocalMarkdownPath: previousLocalMarkdownPath,
                currentWorkspaceDirectoryURL: workspaceDirectoryURL
            )

            // 5. Notifying (independent per-channel deliveries)
            currentStage = .notifying
            try await transition(recordID: id, title: artifact.title, to: .notifying, progress: 0.92)
            let notifyFailure = await runNotifiers(recordingID: id, artifact: artifact, archives: archiveRecords)

            if let archiveFailure {
                try await markFailed(recordID: id, title: artifact.title, stage: .archiving, error: archiveFailure)
                return
            }
            if let notifyFailure {
                try await markFailed(recordID: id, title: artifact.title, stage: .notifying, error: notifyFailure)
                return
            }

            try await transition(recordID: id, title: artifact.title, to: .done, progress: 1.0)
        } catch {
            try? await markFailed(recordID: id, title: displayTitle, stage: currentStage, error: error)
        }
    }

    private func runArchives(
        recordingID: String,
        artifact: MeetingArtifact,
        previousLocalMarkdownPath: String?,
        currentWorkspaceDirectoryURL: URL
    ) async -> (records: [ArchiveRecord], firstError: Error?) {
        let existingDeliveries = (try? await stateStore.deliveries(forRecordingID: recordingID)) ?? []
        var archiveRecords: [ArchiveRecord] = []
        var firstError: Error?

        for target in archiveTargets {
            if let existing = existingDeliveries.first(where: {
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
                            ?? currentWorkspaceDirectoryURL.standardizedFileURL.path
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
        archives: [ArchiveRecord]
    ) async -> Error? {
        let existingDeliveries = (try? await stateStore.deliveries(forRecordingID: recordingID)) ?? []
        var firstError: Error?

        for notifier in notifiers {
            if existingDeliveries.contains(where: {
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
        incrementAttempt: Bool = false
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
            stageProgress: progress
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
            message: message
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
