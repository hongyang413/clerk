import ClerkCore
import Darwin
import Foundation

public actor WorkerService {
    private let asrProvider: any ASRProvider
    private let diarizationProvider: any DiarizationProvider
    private let nullDiarizationProvider = NullDiarizationProvider()
    private let modelManager: ModelManager
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var lastActivityDate: Date = Date()

    public init(
        modelsDirectory: URL = WorkerProcessManager.defaultModelsDirectory,
        bundledModelsDirectory: URL? = ModelManager.defaultBundledModelsDirectory,
        asrProvider: (any ASRProvider)? = nil,
        diarizationProvider: (any DiarizationProvider)? = nil
    ) {
        self.modelManager = ModelManager(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
        self.asrProvider = asrProvider ?? MlxQwen3ASRProvider(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
        self.diarizationProvider = diarizationProvider ?? SpeechToArgmaxDiarizationProvider(
            modelsDirectory: modelsDirectory,
            bundledModelsDirectory: bundledModelsDirectory
        )
    }

    public nonisolated func makeHandlers(onShutdown: @escaping @Sendable () -> Void) -> WorkerServiceHandlers {
        WorkerServiceHandlers(
            health: { [weak self] in
                guard let self else {
                    return WorkerHealth(status: "stopping")
                }
                return await self.health()
            },
            capabilities: { [weak self] in
                guard let self else {
                    return WorkerCapabilities(asrProviders: [], diarizationProviders: [], alignments: [], supportedQuantizations: [])
                }
                return await self.capabilities()
            },
            modelStatus: { [weak self] in
                guard let self else {
                    return WorkerModelStatus(ready: false, models: [:])
                }
                return await self.modelStatus()
            },
            runJob: { [weak self] request in
                guard let self else {
                    return AsyncThrowingStream { $0.finish() }
                }
                return self.runJob(request)
            },
            cancelJob: { [weak self] jobID in
                guard let self else { return false }
                return await self.cancelJob(id: jobID)
            },
            unloadModels: { [weak self] in
                guard let self else { return }
                await self.unloadModels()
            },
            shutdown: { [weak self] in
                await self?.unloadModels()
                onShutdown()
            }
        )
    }

    public func health() async -> WorkerHealth {
        var loaded: [String] = []
        if let mlx = asrProvider as? MlxQwen3ASRProvider {
            loaded.append(contentsOf: await mlx.loadedModelNames())
        }
        if let hybrid = diarizationProvider as? SpeechToArgmaxDiarizationProvider {
            loaded.append(contentsOf: await hybrid.loadedModelNames())
        }
        let idle = activeTasks.isEmpty ? Date().timeIntervalSince(lastActivityDate) : 0
        return WorkerHealth(
            status: "ok",
            loadedModels: loaded,
            memoryBytes: Self.currentProcessMemoryBytes(),
            idleSeconds: idle
        )
    }

    public func capabilities() -> WorkerCapabilities {
        WorkerCapabilities(
            asrProviders: [asrProvider.id],
            diarizationProviders: [diarizationProvider.id, nullDiarizationProvider.id],
            alignments: ["timestamp_overlap", "diarize_first", "passthrough"],
            supportedQuantizations: ["4bit", "5bit", "8bit"]
        )
    }

    public func modelStatus() async -> WorkerModelStatus {
        await modelManager.status()
    }

    public func idleSeconds() -> Double {
        guard activeTasks.isEmpty else { return 0 }
        return Date().timeIntervalSince(lastActivityDate)
    }

    public nonisolated func runJob(_ request: WorkerJobRequest) -> AsyncThrowingStream<WorkerJobStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.executeJob(request, continuation: continuation)
            }
            Task {
                await self.registerTask(id: request.jobID, task: task)
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func cancelJob(id: String) -> Bool {
        guard let task = activeTasks.removeValue(forKey: id) else {
            return false
        }
        task.cancel()
        lastActivityDate = Date()
        return true
    }

    public func unloadModels() async {
        await asrProvider.unload()
        await diarizationProvider.unload()
        lastActivityDate = Date()
    }

    private func registerTask(id: String, task: Task<Void, Never>) {
        activeTasks[id] = task
        lastActivityDate = Date()
    }

    private func unregisterTask(id: String) {
        activeTasks.removeValue(forKey: id)
        lastActivityDate = Date()
    }

    private func executeJob(
        _ request: WorkerJobRequest,
        continuation: AsyncThrowingStream<WorkerJobStreamEvent, Error>.Continuation
    ) async {
        defer {
            Task { [weak self] in
                await self?.unregisterTask(id: request.jobID)
            }
        }

        let wavURL = URL(fileURLWithPath: request.wavPath)
        let audioName = wavURL.lastPathComponent
        let debugDirURL = request.debugOutputDirectory.flatMap { path -> URL? in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed, isDirectory: true)
        }
        var currentStage = "transcribing"

        do {
            try Task.checkCancellation()
            continuation.yield(.progress(stage: "transcribing", progress: 0.1))

            let asrOptions = ASROptions(
                provider: request.asr.provider,
                model: request.asr.model,
                language: request.asr.language,
                enableForcedAligner: request.asr.enableForcedAligner
            )
            let transcript = try await asrProvider.transcribe(wavURL: wavURL, options: asrOptions)
            if let debugDirURL {
                Self.writeASRDebugLog(transcript: transcript, audioName: audioName, to: debugDirURL)
            }
            try Task.checkCancellation()
            continuation.yield(.progress(stage: "transcribing", progress: 0.5))

            let diarOptions = DiarizationOptions(
                provider: request.diarization.provider,
                enabled: request.diarization.enabled,
                minDurationSeconds: request.diarization.minDurationSeconds
            )

            let duration = transcript.duration > 0
                ? transcript.duration
                : (DiarizationGuard.wavDurationSeconds(url: wavURL) ?? 0)

            let turns: [SpeakerTurn]
            let usedDiarizationProvider: String
            var speechSwiftTurns: [SpeakerTurn]?
            var speechSwiftSpeakerCount: Int?
            let diarizationSkipped: Bool
            if DiarizationGuard.shouldRunDiarization(durationSeconds: duration, options: diarOptions) {
                diarizationSkipped = false
                currentStage = "diarizing"
                continuation.yield(.progress(stage: "diarizing", progress: 0.65))
                if let hybrid = diarizationProvider as? SpeechToArgmaxDiarizationProvider {
                    let detailed = try await hybrid.diarizeDetailed(wavURL: wavURL, options: diarOptions)
                    turns = detailed.argmaxTurns
                    speechSwiftTurns = detailed.speechSwiftTurns
                    speechSwiftSpeakerCount = detailed.speechSwiftSpeakerCount
                } else {
                    turns = try await diarizationProvider.diarize(wavURL: wavURL, options: diarOptions)
                }
                usedDiarizationProvider = diarizationProvider.id
            } else {
                diarizationSkipped = true
                turns = try await nullDiarizationProvider.diarize(wavURL: wavURL, options: diarOptions)
                usedDiarizationProvider = nullDiarizationProvider.id
            }
            if let debugDirURL {
                Self.writeDiarizationDebugLogs(
                    speechSwiftTurns: speechSwiftTurns,
                    speechSwiftSpeakerCount: speechSwiftSpeakerCount,
                    argmaxTurns: turns,
                    provider: usedDiarizationProvider,
                    duration: duration,
                    skipped: diarizationSkipped,
                    to: debugDirURL
                )
            }
            try Task.checkCancellation()

            currentStage = "aligning"
            continuation.yield(.progress(stage: "aligning", progress: 0.9))
            let strategy: any AlignmentStrategy
            switch request.alignment {
            case "diarize_first":
                strategy = DiarizeFirstStrategy()
            case "passthrough":
                strategy = PassthroughAlignmentStrategy()
            default:
                strategy = TimestampOverlapStrategy()
            }

            let aligned = strategy.align(transcript: transcript, turns: turns, audioName: audioName)
            if let debugDirURL {
                Self.writeAlignedDebugLog(aligned: aligned, to: debugDirURL)
            }
            continuation.yield(.completed(result: aligned))
            continuation.finish()
        } catch is CancellationError {
            continuation.yield(.failed(stage: currentStage, message: "Job \(request.jobID) cancelled"))
            continuation.finish()
        } catch {
            continuation.yield(.failed(stage: currentStage, message: error.localizedDescription))
            continuation.finish()
        }
    }

    private static func writeASRDebugLog(transcript: TranscriptResult, audioName: String, to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let totalWords = transcript.segments.reduce(0) { $0 + ($1.words?.count ?? 0) }
        let zeroDurationWords = transcript.segments.reduce(0) { acc, seg in
            acc + (seg.words?.filter { $0.end <= $0.start }.count ?? 0)
        }

        var lines: [String] = [
            "=== 01 ASR 原始转写日志 ===",
            "音频文件: \(audioName)",
            "识别语言: \(transcript.language)",
            "音频时长: \(formatHMS(transcript.duration)) (\(String(format: "%.2f", transcript.duration))s)",
            "分段数量: \(transcript.segments.count)",
            "对齐词总数: \(totalWords)",
            "零时长词数: \(zeroDurationWords)",
            "",
            "--- 分段转写内容 ---",
        ]
        for (idx, seg) in transcript.segments.enumerated() {
            let wordCount = seg.words?.count ?? 0
            lines.append("[\(idx + 1)] [\(formatHMS(seg.start)) - \(formatHMS(seg.end))] (words=\(wordCount)) \(seg.text)")
        }
        try? lines.joined(separator: "\n").write(
            to: directory.appendingPathComponent("01_asr.log"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func writeDiarizationDebugLogs(
        speechSwiftTurns: [SpeakerTurn]?,
        speechSwiftSpeakerCount: Int?,
        argmaxTurns: [SpeakerTurn],
        provider: String,
        duration: Double,
        skipped: Bool,
        to directory: URL
    ) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let speechContent: String
        if skipped {
            speechContent = [
                "=== 02a speech-swift (Community-1) 说话人分离日志 ===",
                "状态: skipped (recording shorter than threshold or disabled)",
                "音频时长: \(formatHMS(duration))",
            ].joined(separator: "\n")
        } else {
            let turns = speechSwiftTurns ?? []
            speechContent = formatDiarizationLog(
                title: "02a speech-swift (Community-1) 说话人分离日志",
                engine: "speech-swift (Community-1)",
                duration: duration,
                inferredSpeakerCount: speechSwiftSpeakerCount,
                turns: turns,
                note: turns.isEmpty ? "当前后端未返回 speech-swift 独立时间轴片段" : nil
            )
        }
        try? speechContent.write(
            to: directory.appendingPathComponent("02a_diarization_speech_swift.log"),
            atomically: true,
            encoding: .utf8
        )

        let argmaxContent: String
        if skipped {
            argmaxContent = [
                "=== 02b Argmax SpeakerKit 说话人分离日志 ===",
                "状态: skipped (recording shorter than threshold or disabled)",
                "音频时长: \(formatHMS(duration))",
            ].joined(separator: "\n")
        } else {
            let engineLabel = provider == "speech-swift-argmax"
                ? "argmax-speakerkit (useExclusiveReconciliation=false)"
                : provider
            argmaxContent = formatDiarizationLog(
                title: "02b Argmax SpeakerKit 说话人分离日志",
                engine: engineLabel,
                duration: duration,
                inferredSpeakerCount: speechSwiftSpeakerCount,
                turns: argmaxTurns,
                note: nil
            )
        }
        try? argmaxContent.write(
            to: directory.appendingPathComponent("02b_diarization_argmax.log"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func formatDiarizationLog(
        title: String,
        engine: String,
        duration: Double,
        inferredSpeakerCount: Int?,
        turns: [SpeakerTurn],
        note: String?
    ) -> String {
        var durationBySpeaker: [String: Double] = [:]
        var countBySpeaker: [String: Int] = [:]
        var under200msCount = 0
        for turn in turns {
            let dur = max(0, turn.end - turn.start)
            durationBySpeaker[turn.speakerID, default: 0] += dur
            countBySpeaker[turn.speakerID, default: 0] += 1
            if dur < 0.2 {
                under200msCount += 1
            }
        }
        let sortedTurns = turns.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.end < $1.end
        }
        var overlapPairs = 0
        for i in 0 ..< sortedTurns.count {
            var j = i + 1
            while j < sortedTurns.count && sortedTurns[j].start < sortedTurns[i].end {
                if sortedTurns[j].speakerID != sortedTurns[i].speakerID {
                    overlapPairs += 1
                }
                j += 1
            }
        }
        let sortedSpeakers = durationBySpeaker.keys.sorted()

        var lines: [String] = [
            "=== \(title) ===",
            "分离引擎: \(engine)",
            "音频时长: \(formatHMS(duration))",
        ]
        if let inferredSpeakerCount {
            lines.append("推断说话人数: \(inferredSpeakerCount)")
        }
        lines.append("实际说话人数: \(sortedSpeakers.count)")
        lines.append("时间片段数: \(turns.count)")
        lines.append("短于0.2s碎片数: \(under200msCount)")
        lines.append("不同说话人重叠对数: \(overlapPairs)")
        if let note {
            lines.append("备注: \(note)")
        }
        lines.append("")
        lines.append("--- 说话人统计 ---")
        for speaker in sortedSpeakers {
            let sec = durationBySpeaker[speaker] ?? 0
            let cnt = countBySpeaker[speaker] ?? 0
            lines.append("\(speaker): \(cnt) 段, 累计发言 \(String(format: "%.1f", sec))s")
        }
        lines.append("")
        lines.append("--- 发言时间轴 ---")
        for turn in sortedTurns {
            let dur = max(0, turn.end - turn.start)
            lines.append("[\(formatHMSMillis(turn.start)) - \(formatHMSMillis(turn.end))] (\(String(format: "%.3f", dur))s) \(turn.speakerID)")
        }
        return lines.joined(separator: "\n")
    }

    private static func writeAlignedDebugLog(aligned: AlignedTranscript, to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let speakers = Set(aligned.segments.map(\.speaker)).sorted()
        var lines: [String] = [
            "=== 03 对齐后对话日志 ===",
            "音频: \(aligned.audio)",
            "语言: \(aligned.language)",
            "时长: \(formatHMS(aligned.duration))",
            "说话人: \(speakers.joined(separator: ", ")) (共 \(speakers.count) 位)",
            "对话段数: \(aligned.segments.count)",
            "",
            "--- 对话原文 ---",
        ]
        for seg in aligned.segments {
            lines.append("[\(formatHMS(seg.start)) - \(formatHMS(seg.end))] \(seg.speaker): \(seg.text)")
        }
        try? lines.joined(separator: "\n").write(
            to: directory.appendingPathComponent("03_aligned.log"),
            atomically: true,
            encoding: .utf8
        )
    }

    private static func formatHMS(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }

    private static func formatHMSMillis(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let total = Int(clamped)
        let ms = Int(((clamped - Double(total)) * 1000).rounded()) % 1000
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d.%03d", h, m, s, ms)
    }

    private static func currentProcessMemoryBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        return kerr == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}
