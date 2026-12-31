import AppKit
import ClerkCore
import ClerkMacPlatform
import ClerkWorkerKit
import Foundation
import Observation

public enum AppErrorScope: Equatable, Sendable {
    case voiceMemos
    case ai
    case push
    case general
}

public enum VoiceMemosSyncStatus: Equatable, Sendable {
    case idle
    case paused
    case processing
    case permissionRequired
    case directoryNotInitialized
    case error(String)
}

public enum AppStatus: Equatable, Sendable {
    case idle
    case paused
    case processing
    case permissionRequired
    case voiceMemosDirectoryMissing
    case error(AppErrorScope, String)

    public var label: String {
        switch self {
        case .idle:
            return "语音备忘录 · 自动同步"
        case .paused:
            return "自动同步已暂停"
        case .processing:
            return "处理中"
        case .permissionRequired:
            return "需要完全磁盘访问权限"
        case .voiceMemosDirectoryMissing:
            return "语音备忘录 · 待初始化"
        case let .error(scope, message):
            switch scope {
            case .voiceMemos:
                return "语音备忘录异常: \(message)"
            case .ai:
                return "AI 纪要异常: \(message)"
            case .push:
                return "推送异常: \(message)"
            case .general:
                return "处理异常: \(message)"
            }
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .idle:
            return "waveform"
        case .paused:
            return "pause.circle"
        case .processing:
            return "waveform.circle.fill"
        case .permissionRequired:
            return "exclamationmark.triangle.fill"
        case .voiceMemosDirectoryMissing:
            return "waveform"
        case .error:
            return "exclamationmark.circle.fill"
        }
    }
}

public enum MainSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case recordings
    case general
    case modelsAudio
    case remoteAI
    case push

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .recordings: return "我的录音"
        case .general: return "通用"
        case .modelsAudio: return "本地模型"
        case .remoteAI: return "AI 纪要"
        case .push: return "推送配置"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .recordings: return "waveform"
        case .general: return "gearshape"
        case .modelsAudio: return "cpu"
        case .remoteAI: return "sparkles"
        case .push: return "paperplane"
        }
    }
}

public enum SaveStatus: Equatable, Sendable {
    case idle
    case saving
    case saved
    case failed(String)
}

public enum RecordingDeletionMode: Sendable {
    case resetToRawUnprocessed
    case hideFromLibrary
}

public enum MarkdownPreviewTab: String, CaseIterable, Identifiable, Sendable {
    case summary = "会议纪要"
    case dialogue = "对话实录"

    public var id: String { rawValue }
}

private actor LLMDebugRecorder {
    private let directoryURL: URL
    private var exchanges: [LLMDebugExchange] = []

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    func record(_ exchange: LLMDebugExchange) {
        exchanges.append(exchange)
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let totalPromptTokens = exchanges.compactMap(\.usage?.promptTokens).reduce(0, +)
        let totalCompletionTokens = exchanges.compactMap(\.usage?.completionTokens).reduce(0, +)
        let totalTokens = exchanges.compactMap(\.usage?.totalTokens).reduce(0, +)
        let totalCacheHits = exchanges.compactMap(\.usage?.promptCacheHitTokens).reduce(0, +)
        let hasUsage = exchanges.contains { $0.usage != nil }

        let formatter = ISO8601DateFormatter()
        var lines: [String] = [
            "=== 05 LLM 请求与响应日志 ===",
            "累计调用次数: \(exchanges.count)",
        ]
        if hasUsage {
            var tokenLine = "累计 Token 消耗: 输入 \(totalPromptTokens) / 输出 \(totalCompletionTokens) / 合计 \(totalTokens)"
            if totalCacheHits > 0 {
                tokenLine += " (缓存命中 \(totalCacheHits))"
            }
            lines.append(tokenLine)
        }
        lines.append("")

        for (idx, item) in exchanges.enumerated() {
            lines.append("============================================================")
            lines.append("第 \(idx + 1) 次调用: \(item.stage)")
            lines.append("时间: \(formatter.string(from: item.timestamp))")
            lines.append("Endpoint: \(item.endpoint)")
            lines.append("Model: \(item.model)")
            lines.append("Temperature: \(item.temperature)")
            if let format = item.responseFormatName {
                lines.append("Response Format: \(format)")
            }
            lines.append("耗时: \(item.durationMs) ms")
            if let usage = item.usage {
                var usageText = "Token 消耗: 输入 \(usage.promptTokens) / 输出 \(usage.completionTokens) / 合计 \(usage.totalTokens)"
                if let hits = usage.promptCacheHitTokens, hits > 0 {
                    usageText += " (缓存命中 \(hits))"
                }
                lines.append(usageText)
            }
            if let err = item.errorMessage {
                lines.append("错误: \(err)")
            }
            lines.append("")
            lines.append("--- REQUEST MESSAGES ---")
            for msg in item.messages {
                lines.append("[role: \(msg.role)]")
                lines.append(msg.content)
                lines.append("")
            }
            if let content = item.responseContent {
                lines.append("--- RESPONSE ---")
                lines.append(content)
                lines.append("")
            }
        }
        try? lines.joined(separator: "\n").write(
            to: directoryURL.appendingPathComponent("05_llm_io.log"),
            atomically: true,
            encoding: .utf8
        )
    }
}

private final class DynamicPostProcessor: PostProcessor, Sendable {
    let id = "dynamic"
    private let configProvider: @Sendable () async -> ClerkConfig
    private let secretStore: any SecretStore

    init(
        configProvider: @escaping @Sendable () async -> ClerkConfig,
        secretStore: any SecretStore
    ) {
        self.configProvider = configProvider
        self.secretStore = secretStore
    }

    func process(
        transcript: AlignedTranscript,
        context: RecordingContext
    ) async throws -> MeetingArtifact {
        let config = await configProvider()
        if config.localOnlyMode {
            return try await PassthroughPostProcessor().process(transcript: transcript, context: context)
        }

        let archiveDir = config.ai.allowArchiveReadAccess
            ? PipelineCoordinator.resolvedArchiveRoot(config: config)
            : nil

        if config.ai.executionMode == .localAgent {
            guard config.ai.localAgent.isConnectionVerified,
                  let executablePath = LocalAgentBinaryResolver.resolveExecutablePath(
                      for: config.ai.localAgent.provider,
                      customPath: config.ai.localAgent.customBinaryPath
                  ) else {
                return try await PassthroughPostProcessor().process(transcript: transcript, context: context)
            }
            var localConfig = config.ai.localAgent
            localConfig.allowArchiveReadAccess = config.ai.allowArchiveReadAccess
            let processor = LocalAgentPostProcessor(
                config: localConfig,
                archiveDirectoryURL: archiveDir,
                summaryPrompt: config.ai.effectiveSummaryPrompt,
                domainGlossary: config.ai.domainGlossary,
                resolvedExecutableOverride: executablePath
            )
            return try await processor.process(transcript: transcript, context: context)
        }

        let activeProfile = config.ai.profile(for: config.ai.provider)
        if !activeProfile.isConnectionVerified {
            return try await PassthroughPostProcessor().process(transcript: transcript, context: context)
        }

        let perProviderKey = (try? await secretStore.get(SecretKeys.aiAPIKey(for: config.ai.provider)))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let apiKey: String
        if !perProviderKey.isEmpty {
            apiKey = perProviderKey
        } else {
            apiKey = (try? await secretStore.get(SecretKeys.aiAPIKey))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let trimmedModel = config.ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = config.ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty,
              !trimmedModel.isEmpty,
              let baseURL = URL(string: trimmedURL),
              let scheme = baseURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              baseURL.host != nil else {
            return try await PassthroughPostProcessor().process(transcript: transcript, context: context)
        }

        let recorder: LLMDebugRecorder? = context.debugOutputDirectory.flatMap { path in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return LLMDebugRecorder(directoryURL: URL(fileURLWithPath: trimmed, isDirectory: true))
        }

        let onExchange: (@Sendable (LLMDebugExchange) async -> Void)?
        if let recorder {
            onExchange = { exchange in
                await recorder.record(exchange)
            }
        } else {
            onExchange = nil
        }

        let client = OpenAICompatibleClient(
            baseURL: baseURL,
            apiKey: apiKey,
            model: config.ai.model,
            onExchange: onExchange
        )
        let processor = WorkflowPostProcessor(
            client: client,
            chunkCharacterLimit: config.ai.chunkCharacterLimit,
            summaryPrompt: config.ai.effectiveSummaryPrompt,
            domainGlossary: config.ai.domainGlossary,
            archiveDirectoryURL: archiveDir
        )
        return try await processor.process(transcript: transcript, context: context)
    }
}

@MainActor
@Observable
public final class AppViewModel {
    private static let onboardingCompletedKey = "onboarding_completed"
    private static let baselineIgnoredCountKey = "baseline_ignored_count"
    private static let baselineDeferredCutoffKey = "baseline_deferred_cutoff_at"

    public var config: ClerkConfig = ClerkConfig()
    public var aiAPIKey: String = ""
    private var aiAPIKeysByProvider: [AIProviderPreset: String] = [:]
    public var feishuAppSecret: String = ""

    private struct SettingsSnapshot: Equatable {
        var config: ClerkConfig
        var aiAPIKey: String
        var aiAPIKeysByProvider: [AIProviderPreset: String]
        var feishuAppSecret: String
    }

    public let audioPlayer = RecordingAudioPlayer()
    public var onOpenMarkdownPreview: ((RecordingRecord, MarkdownPreviewTab?) -> Void)?
    public var onRecordingsDeleted: (([String]) -> Void)?

    public var selectedSection: MainSection = .recordings
    public var hasFinishedInitialBootstrap: Bool = false
    public var hasCompletedOnboardingWizard: Bool = false
    public var saveStatus: SaveStatus = .idle

    private var savedSettingsSnapshot: SettingsSnapshot?

    private var effectiveAIAPIKeysByProvider: [AIProviderPreset: String] {
        var keys = aiAPIKeysByProvider
        keys[config.ai.provider] = aiAPIKey
        return keys
    }

    private var currentSettingsSnapshot: SettingsSnapshot {
        SettingsSnapshot(
            config: config,
            aiAPIKey: aiAPIKey,
            aiAPIKeysByProvider: effectiveAIAPIKeysByProvider,
            feishuAppSecret: feishuAppSecret
        )
    }

    public var hasUnsavedSettingsChanges: Bool {
        guard hasFinishedInitialBootstrap, let savedSettingsSnapshot else { return false }
        return currentSettingsSnapshot != savedSettingsSnapshot
    }

    public var hasFullDiskAccess: Bool = false
    public var fullDiskAccessStatus: FullDiskAccessStatus = .denied
    public var voiceMemosDirectoryStatus: VoiceMemosDirectoryStatus = .notFound
    public var matchedPermissionProbePath: String?
    public var baselineDeferredCutoffDate: Date?
    public var isWatching: Bool = false
    public var isPaused: Bool = false
    public var isRescanning: Bool = false
    public var pendingCloudRecordings: [CloudPendingRecording] = []
    public var lastScanReport: VoiceMemosScanReport?
    public var lastScanFeedback: String?
    public var baselineInitialized: Bool = false
    public var baselineCount: Int = 0

    public var isWaitingForVoiceMemosDirectory: Bool {
        hasFullDiskAccess && voiceMemosDirectoryStatus == .notFound
    }

    public struct InlineToast: Equatable, Identifiable {
        public enum Action: Equatable {
            case pushToExternal(recordingID: String)
            case openFeishuDoc(recordingID: String)
            case revealLocalExport(recordingID: String)
        }

        public let id = UUID()
        public let message: String
        public let action: Action?
    }

    public var activeProgress: PipelineProgressSnapshot?
    public var toastNotice: InlineToast?
    private var toastDismissTask: Task<Void, Never>?
    public var popoverStatusNotice: String?
    private var popoverNoticeTask: Task<Void, Never>?
    public var recentRecordings: [RecordingRecord] = []
    public var allRecordings: [RecordingRecord] = []
    public var hiddenRecordingCount: Int = 0
    public var deliveriesByRecordingID: [String: [DeliveryRecord]] = [:]
    public var aiSummaryAvailableByRecordingID: [String: Bool] = [:]

    public var queuedRecordingCount: Int {
        allRecordings.filter { $0.status == .queued }.count
    }

    public var isAIConfiguredForResummarize: Bool {
        if config.ai.executionMode == .localAgent {
            return isLocalAgentConnectionVerified
        }
        return hasCompleteAICredentials
    }

    public var feishuArchiveTargetParseResult: FeishuArchiveTargetParseResult {
        FeishuSetupHelper.parseArchiveTarget(from: config.feishu.rootFolderToken)
    }

    public var feishuArchiveTargetValidationError: String? {
        if case let .invalid(reason) = feishuArchiveTargetParseResult {
            return reason
        }
        return nil
    }

    public var isFeishuConfiguredForPush: Bool {
        guard config.feishu.enabled else { return false }
        return !config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            feishuArchiveTargetValidationError == nil
    }

    public var localDirectoryPushValidationError: String? {
        LocalDirectoryArchive.validateTargetPath(
            config.localDirectoryPush.directoryPath,
            againstArchiveRoot: config.localArchiveDirectory
        )
    }

    public var isLocalDirectoryConfiguredForPush: Bool {
        config.localDirectoryPush.enabled && localDirectoryPushValidationError == nil
    }

    public func isPushProviderConfigured(_ provider: PushProvider) -> Bool {
        switch provider {
        case .feishu:
            return isFeishuConfiguredForPush
        case .localDirectory:
            return isLocalDirectoryConfiguredForPush
        }
    }

    public var configuredPushProviders: [PushProvider] {
        PushProvider.allCases.filter { isPushProviderConfigured($0) }
    }

    public var hasAnyConfiguredPushProvider: Bool {
        !configuredPushProviders.isEmpty
    }

    public var modelStatus: WorkerModelStatus = WorkerModelStatus(ready: false, models: [:])
    public var modelDownloadProgress: [String: Double] = [:]
    public var modelDownloadSpeed: [String: Double] = [:]
    public var modelDownloadSource: [String: String] = [:]
    public var modelErrors: [String: String] = [:]
    public var detectedLocalModelCaches: [String: DetectedLocalModelCache] = [:]
    public var isImportingDetectedModels = false
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]

    public var isDownloadingModels: Bool {
        !activeDownloadTasks.isEmpty
    }

    public func isDownloadingModel(_ modelID: String) -> Bool {
        activeDownloadTasks[modelID] != nil
    }

    public var lastError: String?
    public var lastErrorScope: AppErrorScope?
    public var voiceMemosError: String?
    public var aiRuntimeError: String?
    public var pushRuntimeError: String?

    public var isTestingAI: Bool = false
    public var aiTestResult: String?
    public var localAgentDetectedPath: String?
    public var localAgentDetectedVersion: String?
    public var localAgentVersionOutdated: Bool = false
    public var isDetectingLocalAgent: Bool = false
    public var localAgentTerminalFeedback: String?
    public var localAgentModelCatalog: LocalAgentModelCatalog?
    public var isLoadingLocalAgentModels: Bool = false
    private var verifiedLocalAgentSignature: String?
    private var verifiedAIConnectionSignatures: [AIProviderPreset: String] = [:]
    public var verifiedAIConnectionSignature: String? {
        verifiedAIConnectionSignatures[config.ai.provider]
    }
    public var isTestingFeishu: Bool = false
    public var feishuTestResult: String?

    public var isVerifyingFeishu: Bool = false
    public var feishuVerifyResult: String?
    public var feishuCredentialsVerified: Bool = false
    public var isLookingUpFeishuUser: Bool = false
    public var feishuUserLookupResult: String?
    public var isLoadingFeishuChats: Bool = false
    public var feishuBotChats: [FeishuChatSummary] = []
    public var feishuChatsError: String?
    public var isSettingUpFeishuFolder: Bool = false
    public var feishuFolderSetupResult: String?
    public var feishuCreatedFolderURL: String?

    public var hasRequiredModelsReady: Bool {
        areUserManagedModelsReady
    }

    public var hasCompletedRequiredSetup: Bool {
        hasFullDiskAccess && (baselineInitialized || baselineDeferredCutoffDate != nil) && hasRequiredModelsReady
    }

    public var needsOnboarding: Bool {
        !hasCompletedRequiredSetup || !hasCompletedOnboardingWizard
    }

    public static func areAICredentialsComplete(
        baseURLString: String,
        apiKey: String,
        model: String
    ) -> Bool {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty,
              !trimmedModel.isEmpty,
              let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return false
        }
        return true
    }

    public var hasCompleteAICredentials: Bool {
        Self.areAICredentialsComplete(
            baseURLString: config.ai.baseURL,
            apiKey: aiAPIKey,
            model: config.ai.model
        )
    }

    public static func aiConnectionSignature(
        provider: AIProviderPreset,
        baseURL: String,
        model: String,
        apiKey: String
    ) -> String {
        [
            provider.rawValue,
            baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
        ].joined(separator: "|")
    }

    public var currentAIConnectionSignature: String {
        Self.aiConnectionSignature(
            provider: config.ai.provider,
            baseURL: config.ai.baseURL,
            model: config.ai.model,
            apiKey: aiAPIKey
        )
    }

    public static func localAgentConnectionSignature(
        config: LocalAgentConfig,
        resolvedBinaryPath: String?
    ) -> String {
        let modelKey = config.followCLIDefaultModel
            ? "__cli_default__"
            : (config.effectiveModel ?? "")
        return [
            config.provider.rawValue,
            config.customBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines),
            resolvedBinaryPath ?? "",
            modelKey,
            config.reasoningEffort.rawValue,
        ].joined(separator: "|")
    }

    public var currentLocalAgentSignature: String {
        Self.localAgentConnectionSignature(
            config: config.ai.localAgent,
            resolvedBinaryPath: localAgentDetectedPath
        )
    }

    public var isRemoteAIConnectionVerified: Bool {
        hasCompleteAICredentials && verifiedAIConnectionSignatures[config.ai.provider] == currentAIConnectionSignature
    }

    public var isLocalAgentConnectionVerified: Bool {
        localAgentDetectedPath != nil
            && config.ai.localAgent.isConnectionVerified
            && verifiedLocalAgentSignature == currentLocalAgentSignature
    }

    public var isAIConnectionVerified: Bool {
        if config.ai.executionMode == .localAgent {
            return isLocalAgentConnectionVerified
        }
        return isRemoteAIConnectionVerified
    }

    public var isAISummaryEnabled: Bool {
        isAIConnectionVerified && !config.localOnlyMode
    }

    public var isAIReady: Bool {
        isAISummaryEnabled
    }

    public var activeAIStatusDescription: String {
        if config.ai.executionMode == .localAgent {
            let local = config.ai.localAgent
            let modelLabel: String
            if local.followCLIDefaultModel {
                modelLabel = "默认"
            } else if let option = selectedLocalAgentModelOption {
                modelLabel = option.displayName
            } else if let effective = local.effectiveModel, !effective.isEmpty {
                modelLabel = effective
            } else {
                modelLabel = "默认"
            }
            if local.reasoningEffort != .cliDefault {
                return "本地 Agent · \(local.provider.displayName) · \(modelLabel)（\(local.reasoningEffort.rawValue)）"
            }
            return "本地 Agent · \(local.provider.displayName) · \(modelLabel)"
        }
        return "\(config.ai.provider.displayName) · \(config.ai.model)"
    }

    public var availableLocalAgentModels: [LocalAgentModelOption] {
        let provider = config.ai.localAgent.provider
        if let catalog = localAgentModelCatalog, catalog.provider == provider {
            return catalog.models
        }
        return provider.fallbackModelOptions
    }

    public var selectedLocalAgentModelOption: LocalAgentModelOption? {
        guard !config.ai.localAgent.followCLIDefaultModel,
              let effective = config.ai.localAgent.effectiveModel else {
            return nil
        }
        return availableLocalAgentModels.first { $0.id == effective }
    }

    public var availableLocalAgentEfforts: [LocalAgentReasoningEffort] {
        if let option = selectedLocalAgentModelOption {
            if option.supportedEfforts.isEmpty {
                return [.cliDefault]
            }
            return [.cliDefault] + option.supportedEfforts
        }
        return [.cliDefault, .low, .medium, .high]
    }

    public func refreshLocalAgentModels() async {
        guard let executablePath = localAgentDetectedPath else { return }
        let provider = config.ai.localAgent.provider
        isLoadingLocalAgentModels = true
        defer { isLoadingLocalAgentModels = false }
        let catalog = await LocalAgentBinaryResolver.fetchModelCatalog(
            provider: provider,
            executablePath: executablePath
        )
        guard config.ai.localAgent.provider == provider else { return }
        localAgentModelCatalog = catalog
        let hadUnsavedBeforeClamp = hasUnsavedSettingsChanges
        let wasVerifiedBeforeClamp = isLocalAgentConnectionVerified
        let previousEffort = config.ai.localAgent.reasoningEffort
        clampUnsupportedLocalAgentEffortIfNeeded()
        if config.ai.localAgent.reasoningEffort != previousEffort {
            if wasVerifiedBeforeClamp && localAgentDetectedPath != nil {
                verifiedLocalAgentSignature = currentLocalAgentSignature
            }
            if !hadUnsavedBeforeClamp {
                savedSettingsSnapshot = currentSettingsSnapshot
            }
        }
    }

    public func selectLocalAgentModel(id: String?, followCLIDefault: Bool) {
        config.ai.localAgent.followCLIDefaultModel = followCLIDefault
        config.ai.localAgent.model = followCLIDefault ? "" : (id ?? "")
        clampUnsupportedLocalAgentEffortIfNeeded()
        aiTestResult = nil
        autoSaveNow()
    }

    public func selectLocalAgentReasoningEffort(_ effort: LocalAgentReasoningEffort) {
        guard effort != config.ai.localAgent.reasoningEffort else { return }
        config.ai.localAgent.reasoningEffort = effort
        aiTestResult = nil
        autoSaveNow()
    }

    private func clampUnsupportedLocalAgentEffortIfNeeded() {
        let current = config.ai.localAgent.reasoningEffort
        guard current != .cliDefault else { return }
        let supported = availableLocalAgentEfforts
        if !supported.contains(current) {
            let nonDefault = supported.filter { $0 != .cliDefault }
            config.ai.localAgent.reasoningEffort = nonDefault.isEmpty
                ? .cliDefault
                : LocalAgentReasoningEffort.recommendedDefault(forSupportedEfforts: nonDefault)
        }
    }

    public var effectiveAIModeLabel: String {
        if isAISummaryEnabled {
            return "AI 纪要已就绪"
        }
        if isAIConnectionVerified && config.localOnlyMode {
            return "仅本地模式（AI 已关闭）"
        }
        return "AI 未配置（当前仅本地）"
    }

    public func refreshLocalAgentDetection(includeModelCatalog: Bool = true) async {
        isDetectingLocalAgent = true
        defer { isDetectingLocalAgent = false }
        let requestedProvider = config.ai.localAgent.provider
        let requestedCustomPath = config.ai.localAgent.customBinaryPath
        let detection = await LocalAgentBinaryResolver.detect(
            provider: requestedProvider,
            customPath: requestedCustomPath
        )
        guard config.ai.localAgent.provider == requestedProvider,
              config.ai.localAgent.customBinaryPath == requestedCustomPath else {
            return
        }
        localAgentDetectedPath = detection.executablePath
        localAgentDetectedVersion = detection.version
        localAgentVersionOutdated = detection.isVersionOutdated
        if detection.executablePath != nil {
            localAgentTerminalFeedback = nil
        }
        if detection.executablePath != nil
            && config.ai.localAgent.isConnectionVerified
            && verifiedLocalAgentSignature == nil {
            verifiedLocalAgentSignature = currentLocalAgentSignature
        }
        if includeModelCatalog && detection.executablePath != nil {
            await refreshLocalAgentModels()
        }
    }

    public func selectLocalAgentProvider(_ provider: LocalAgentProvider) {
        guard provider != config.ai.localAgent.provider else { return }
        config.ai.localAgent.provider = provider
        config.ai.localAgent.model = ""
        config.ai.localAgent.followCLIDefaultModel = false
        config.ai.localAgent.reasoningEffort = provider.defaultReasoningEffort
        config.ai.localAgent.isConnectionVerified = false
        verifiedLocalAgentSignature = nil
        localAgentModelCatalog = nil
        aiTestResult = nil
        localAgentTerminalFeedback = nil
        localAgentVersionOutdated = false
        localAgentDetectedPath = nil
        localAgentDetectedVersion = nil
        autoSaveNow()
        Task { await refreshLocalAgentDetection() }
    }

    public func openLocalAgentCommandInTerminal(action: LocalAgentCLIAction) {
        let provider = config.ai.localAgent.provider
        let cmd = LocalAgentTerminalScript.command(for: provider, action: action)
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)

        guard FileManager.default.fileExists(atPath: terminalURL.path) else {
            copyToClipboard(cmd)
            localAgentTerminalFeedback = "无法自动打开系统终端，已将命令复制到剪贴板，请手动打开终端粘贴运行。"
            return
        }

        do {
            let scriptURL = try LocalAgentTerminalScript.writeTemporaryScript(for: provider, action: action)
            let configuration = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: terminalURL, configuration: configuration) { [weak self] _, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if error != nil {
                        self.copyToClipboard(cmd)
                        self.localAgentTerminalFeedback = "无法自动打开系统终端，已将命令复制到剪贴板，请手动打开终端粘贴运行。"
                    } else {
                        self.localAgentTerminalFeedback = "已在系统终端打开 \(provider.displayName) \(action.displayTitle)命令，完成后请返回此处点击「重新检测」。"
                    }
                }
            }
        } catch {
            copyToClipboard(cmd)
            localAgentTerminalFeedback = "无法自动打开系统终端，已将命令复制到剪贴板，请手动打开终端粘贴运行。"
        }
    }

    public func selectAIExecutionMode(_ mode: AIExecutionMode) {
        guard mode != config.ai.executionMode else { return }
        config.ai.executionMode = mode
        aiTestResult = nil
        if mode == .localAgent {
            Task { await refreshLocalAgentDetection() }
        }
        autoSaveNow()
    }

    public func selectAIProvider(_ provider: AIProviderPreset) {
        guard provider != config.ai.provider else { return }
        let previousProvider = config.ai.provider
        aiAPIKeysByProvider[previousProvider] = aiAPIKey
        let previousVerified = isRemoteAIConnectionVerified
        if !previousVerified {
            verifiedAIConnectionSignatures.removeValue(forKey: previousProvider)
        }
        config.ai.switchProvider(to: provider, currentProviderVerified: previousVerified)
        aiAPIKey = aiAPIKeysByProvider[provider] ?? ""
        aiTestResult = nil
        autoSaveNow()
    }

    public var attentionRecordingCount: Int {
        allRecordings.filter { record in
            record.status == .failed
                || RecordingDisplay.isInProgress(record.status)
                || hasFailedDelivery(for: record.id)
        }.count
    }

    public var hasAttentionFailures: Bool {
        allRecordings.contains { record in
            record.status == .failed || hasFailedDelivery(for: record.id)
        }
    }

    public var focusFailedRecordingsRequestID: Int = 0

    public func openFailedRecordingsFilter() {
        selectedSection = .recordings
        focusFailedRecordingsRequestID &+= 1
    }

    public var voiceMemosSyncStatus: VoiceMemosSyncStatus {
        if !hasFullDiskAccess {
            return .permissionRequired
        }
        if activeProgress != nil {
            return .processing
        }
        if isPaused {
            return .paused
        }
        if let voiceMemosError, !voiceMemosError.isEmpty {
            return .error(voiceMemosError)
        }
        if isWaitingForVoiceMemosDirectory {
            return .directoryNotInitialized
        }
        return .idle
    }

    public var appStatus: AppStatus {
        if !hasFullDiskAccess {
            return .permissionRequired
        }
        if activeProgress != nil {
            return .processing
        }
        if isPaused {
            return .paused
        }
        if let lastError, !lastError.isEmpty {
            return .error(lastErrorScope ?? .general, lastError)
        }
        if isWaitingForVoiceMemosDirectory {
            return .voiceMemosDirectoryMissing
        }
        return .idle
    }

    private func recordError(_ message: String, scope: AppErrorScope) {
        lastError = message
        lastErrorScope = scope
        switch scope {
        case .voiceMemos:
            voiceMemosError = message
        case .ai:
            aiRuntimeError = message
        case .push:
            pushRuntimeError = message
        case .general:
            break
        }
    }

    private func clearError(scope: AppErrorScope) {
        switch scope {
        case .voiceMemos:
            voiceMemosError = nil
        case .ai:
            aiRuntimeError = nil
        case .push:
            pushRuntimeError = nil
        case .general:
            break
        }
        if lastErrorScope == scope {
            lastError = nil
            lastErrorScope = nil
        }
    }

    private func clearAllRuntimeErrors() {
        lastError = nil
        lastErrorScope = nil
        voiceMemosError = nil
        aiRuntimeError = nil
        pushRuntimeError = nil
    }

    private let configStore = ClerkConfigStore()
    private let secretStore = FileSecretStore()
    private let permissionManager = PermissionManager()
    private let loginItemManager = LoginItemManager()
    private let powerManager = PowerAssertionManager()
    private let modelManager = ModelManager()
    private let fileStabilizer = FileStabilizer()
    private let normalizer = AVAudioNormalizer()

    private var stateStore: SQLiteStateStore?
    private var workerManager: WorkerProcessManager?
    private var voiceMemosSource: VoiceMemosSource?
    private var coordinator: PipelineCoordinator?

    private var progressTask: Task<Void, Never>?
    private var backgroundLocalAgentTask: Task<Void, Never>?
    private var backgroundWatchingTask: Task<Void, Never>?
    private var pendingSaveTask: Task<Void, Never>?
    private var saveStatusResetTask: Task<Void, Never>?
    private var scanFeedbackResetTask: Task<Void, Never>?
    private var needsFollowUpRescan = false
    private var pendingPipelineRebuild = false
    private var lastPipelineSignature = ""
    private var hasBootstrapped = false

    public init() {}

    public func bootstrapIfNeeded() async {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        defer { hasFinishedInitialBootstrap = true }

        do {
            config = try await configStore.load()
            config.launchAtLogin = loginItemManager.isEnabled
        } catch {
            recordError("加载配置失败: \(error.localizedDescription)", scope: .general)
        }

        var loadedAIKeys: [AIProviderPreset: String] = [:]
        for preset in AIProviderPreset.allCases {
            loadedAIKeys[preset] = (try? await secretStore.get(SecretKeys.aiAPIKey(for: preset))) ?? ""
        }
        if (loadedAIKeys[config.ai.provider] ?? "").isEmpty {
            let legacyKey = (try? await secretStore.get(SecretKeys.aiAPIKey)) ?? ""
            if !legacyKey.isEmpty {
                loadedAIKeys[config.ai.provider] = legacyKey
            }
        }
        aiAPIKeysByProvider = loadedAIKeys
        aiAPIKey = aiAPIKeysByProvider[config.ai.provider] ?? ""
        feishuAppSecret = (try? await secretStore.get(SecretKeys.feishuAppSecret)) ?? ""

        var rebuiltVerifiedSignatures: [AIProviderPreset: String] = [:]
        for preset in AIProviderPreset.allCases {
            let profile = config.ai.profile(for: preset)
            let key = aiAPIKeysByProvider[preset] ?? ""
            if profile.isConnectionVerified
                && Self.areAICredentialsComplete(baseURLString: profile.baseURL, apiKey: key, model: profile.model) {
                rebuiltVerifiedSignatures[preset] = Self.aiConnectionSignature(
                    provider: preset,
                    baseURL: profile.baseURL,
                    model: profile.model,
                    apiKey: key
                )
            }
        }
        verifiedAIConnectionSignatures = rebuiltVerifiedSignatures
        config.ai.syncCurrentProviderProfile(isVerified: isRemoteAIConnectionVerified)
        localAgentDetectedPath = LocalAgentBinaryResolver.resolveExecutablePath(
            for: config.ai.localAgent.provider,
            customPath: config.ai.localAgent.customBinaryPath
        )
        if config.ai.localAgent.isConnectionVerified && localAgentDetectedPath != nil {
            verifiedLocalAgentSignature = currentLocalAgentSignature
        }
        savedSettingsSnapshot = currentSettingsSnapshot

        do {
            stateStore = try SQLiteStateStore()
        } catch {
            recordError("初始化数据库失败: \(error.localizedDescription)", scope: .general)
            return
        }

        applyPermissionCheck(permissionManager.checkStatus())
        baselineInitialized = (try? await stateStore?.hasInitializedBaseline()) ?? false
        if let savedCutoff = try? await stateStore?.getAppState(key: Self.baselineDeferredCutoffKey),
           let cutoffSeconds = Double(savedCutoff) {
            baselineDeferredCutoffDate = Date(timeIntervalSince1970: cutoffSeconds)
        }
        if let savedCount = try? await stateStore?.getAppState(key: Self.baselineIgnoredCountKey),
           let parsedCount = Int(savedCount) {
            baselineCount = parsedCount
        } else if baselineInitialized {
            baselineCount = (try? await stateStore?.countRecordings(status: .ignoredExisting)) ?? 0
        }

        hasCompletedOnboardingWizard = (try? await stateStore?.getAppState(key: Self.onboardingCompletedKey)) == "true"

        await refreshModelStatus()

        if !hasCompletedOnboardingWizard && hasCompletedRequiredSetup {
            hasCompletedOnboardingWizard = true
            try? await stateStore?.setAppState(key: Self.onboardingCompletedKey, value: "true")
        }

        lastPipelineSignature = currentPipelineSignature()
        await rebuildPipeline()

        await powerManager.setMode(config.powerMode)
        await powerManager.start { [weak self] in
            await self?.handleWakeRescan()
        }

        if hasFullDiskAccess && !baselineInitialized && voiceMemosDirectoryStatus == .accessible {
            await initializeBaselineIfNeeded()
        }

        await refreshRecordings()
        hasFinishedInitialBootstrap = true

        if config.ai.executionMode == .localAgent {
            backgroundLocalAgentTask?.cancel()
            backgroundLocalAgentTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.refreshLocalAgentDetection(includeModelCatalog: true)
            }
        }

        if !needsOnboarding {
            backgroundWatchingTask?.cancel()
            backgroundWatchingTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                try? await self.coordinator?.recoverAndStart()
                guard !Task.isCancelled else { return }
                if !self.isPaused {
                    await self.startWatching()
                }
            }
        }
    }

    public func shutdown() async {
        backgroundLocalAgentTask?.cancel()
        backgroundLocalAgentTask = nil
        backgroundWatchingTask?.cancel()
        backgroundWatchingTask = nil
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveStatusResetTask?.cancel()
        saveStatusResetTask = nil
        scanFeedbackResetTask?.cancel()
        scanFeedbackResetTask = nil
        progressTask?.cancel()
        progressTask = nil
        await voiceMemosSource?.stopWatching()
        await powerManager.stop()
        try? await workerManager?.shutdown()
    }

    // MARK: - Permissions, Baseline & Onboarding

    private func applyPermissionCheck(_ result: PermissionCheckResult) {
        fullDiskAccessStatus = result.fullDiskAccess
        voiceMemosDirectoryStatus = result.voiceMemosDirectory
        matchedPermissionProbePath = result.matchedProbePath
        hasFullDiskAccess = (result.fullDiskAccess == .granted)
    }

    public func refreshPermissions() async {
        applyPermissionCheck(permissionManager.checkStatus())
        if hasFullDiskAccess {
            clearError(scope: .voiceMemos)
            if !baselineInitialized && voiceMemosDirectoryStatus == .accessible {
                await initializeBaselineIfNeeded()
            }
            if !needsOnboarding && !isPaused && !isWatching {
                await startWatching()
            }
            await refreshRecordings()
        } else if isWatching {
            await stopWatching()
        }
    }

    public func openFullDiskAccessSettings() {
        permissionManager.openFullDiskAccessSettings()
    }

    public func deferBaselineAndContinue() async {
        guard hasFullDiskAccess && voiceMemosDirectoryStatus == .notFound else { return }
        if baselineDeferredCutoffDate == nil {
            let cutoff = Date()
            baselineDeferredCutoffDate = cutoff
            try? await stateStore?.setAppState(
                key: Self.baselineDeferredCutoffKey,
                value: String(Int64(cutoff.timeIntervalSince1970))
            )
        }
    }

    public func initializeBaselineIfNeeded() async {
        guard hasFullDiskAccess, voiceMemosDirectoryStatus == .accessible, let coordinator else { return }
        let source = ensureVoiceMemosSource()
        do {
            let insertedCount: Int
            if let cutoff = baselineDeferredCutoffDate {
                let result = try await coordinator.initializeDeferredBaseline(using: source, cutoffDate: cutoff)
                insertedCount = result.ignoredCount
            } else {
                insertedCount = try await coordinator.initializeBaseline(using: source)
            }
            let totalIgnored = (try? await stateStore?.countRecordings(status: .ignoredExisting)) ?? insertedCount
            baselineCount = max(insertedCount, totalIgnored)
            baselineInitialized = true
            try? await stateStore?.setAppState(key: Self.baselineIgnoredCountKey, value: String(baselineCount))
            clearError(scope: .voiceMemos)
            await refreshRecordings()
        } catch {
            await handleVoiceMemosAccessError(error, actionDescription: "建立历史水位线失败")
        }
    }

    public func completeOnboarding(localOnly: Bool) async {
        guard hasCompletedRequiredSetup else { return }
        config.localOnlyMode = localOnly || !isAIConnectionVerified
        await saveConfig()
        try? await stateStore?.setAppState(key: Self.onboardingCompletedKey, value: "true")
        hasCompletedOnboardingWizard = true
        try? await coordinator?.recoverAndStart()
        if !isPaused && !isWatching {
            await startWatching()
        }
        await refreshRecordings()
    }

    // MARK: - Watching & Rescan

    public func startWatching(triggerReconcile: Bool = true) async {
        guard hasFullDiskAccess, !needsOnboarding else { return }
        let source = ensureVoiceMemosSource()
        await source.setScanReportHandler { [weak self] report in
            Task { @MainActor [weak self] in
                self?.applyScanReport(report)
            }
        }
        do {
            let initialReport = try await source.startWatchingWithInitialReport { [weak self] event in
                Task { @MainActor [weak self] in
                    await self?.handleAudioSourceEvent(event)
                }
            }
            isWatching = true
            isPaused = false
            clearError(scope: .voiceMemos)
            if triggerReconcile && baselineInitialized {
                if let initialReport {
                    if !isRescanning {
                        isRescanning = true
                        _ = await reconcileScanReport(initialReport)
                        isRescanning = false
                        if needsFollowUpRescan {
                            await reconcileVoiceMemosSnapshot(isManual: false)
                        }
                    } else {
                        needsFollowUpRescan = true
                    }
                }
            }
        } catch {
            isWatching = false
            await handleVoiceMemosAccessError(error, actionDescription: "启动语音备忘录自动同步失败")
        }
    }

    @discardableResult
    private func ingestDiscoveredAudio(_ audio: DiscoveredAudio) async -> Bool {
        if let title = audio.title {
            _ = try? await stateStore?.updateTitleIfImproved(
                sourcePath: audio.fileURL.path,
                sourceID: audio.sourceID,
                newTitle: title
            )
        }
        guard !audio.isDeleted else { return false }
        if let cutoff = baselineDeferredCutoffDate, audio.recordedAt < cutoff {
            if let inserted = try? await stateStore?.recordBaselineIgnored([audio]), inserted > 0 {
                let totalIgnored = (try? await stateStore?.countRecordings(status: .ignoredExisting)) ?? (baselineCount + inserted)
                baselineCount = max(baselineCount + inserted, totalIgnored)
                try? await stateStore?.setAppState(key: Self.baselineIgnoredCountKey, value: String(baselineCount))
            }
            return false
        }
        return (try? await coordinator?.enqueue(audio)) != nil
    }

    private func handleAudioSourceEvent(_ event: AudioSourceEvent) async {
        guard !isPaused else { return }
        switch event {
        case let .discovered(audio), let .modified(audio):
            if hasFullDiskAccess && voiceMemosDirectoryStatus != .accessible {
                voiceMemosDirectoryStatus = .accessible
            }
            if !baselineInitialized {
                baselineInitialized = true
                try? await stateStore?.markBaselineInitialized()
            }
            _ = await ingestDiscoveredAudio(audio)
            await refreshRecordings()
        case .removed:
            await refreshRecordings()
        }
    }

    public func stopWatching() async {
        await voiceMemosSource?.stopWatching()
        isWatching = false
    }

    public func togglePauseWatching() async {
        if isPaused {
            isPaused = false
            await startWatching()
        } else {
            isPaused = true
            await stopWatching()
        }
    }

    public func handleWakeRescan() async {
        guard hasFullDiskAccess, !needsOnboarding, !isPaused, isWatching else { return }
        await reconcileVoiceMemosSnapshot(isManual: false)
    }

    private func handleVoiceMemosAccessError(_ error: Error, actionDescription: String) async {
        let check = permissionManager.checkStatus()
        if PermissionManager.isPermissionDeniedError(error) || check.fullDiskAccess != .granted {
            applyPermissionCheck(check)
            if !hasFullDiskAccess {
                await stopWatching()
                clearError(scope: .voiceMemos)
                return
            }
            recordError(
                "\(actionDescription): \(error.localizedDescription)（请检查「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中 Clerk 的授权状态）",
                scope: .voiceMemos
            )
            return
        }
        recordError("\(actionDescription): \(error.localizedDescription)", scope: .voiceMemos)
    }

    public func handleForegroundRescan() async {
        guard hasFinishedInitialBootstrap else { return }
        if !hasFullDiskAccess {
            await refreshPermissions()
            return
        }
        guard !needsOnboarding, !isPaused, isWatching else { return }
        await reconcileVoiceMemosSnapshot(isManual: false)
    }

    public func manualRescan() async {
        guard hasFullDiskAccess, !needsOnboarding else { return }
        await reconcileVoiceMemosSnapshot(isManual: true)
    }

    private func reconcileVoiceMemosSnapshot(isManual: Bool = false) async {
        if isRescanning {
            needsFollowUpRescan = true
            return
        }

        isRescanning = true
        defer { isRescanning = false }

        var totalNewlyEnqueued = 0
        var latestReport: VoiceMemosScanReport?

        repeat {
            needsFollowUpRescan = false

            if !isPaused && !isWatching && hasFullDiskAccess && !needsOnboarding {
                await startWatching(triggerReconcile: false)
            }

            let source = ensureVoiceMemosSource()
            do {
                let report = try await source.rescanWithReport(emitEvents: false)
                latestReport = report
                clearError(scope: .voiceMemos)
                totalNewlyEnqueued += await reconcileScanReport(report)
            } catch {
                await handleVoiceMemosAccessError(error, actionDescription: "扫描语音备忘录失败")
                if !hasFullDiskAccess {
                    break
                }
            }
        } while needsFollowUpRescan

        if isManual, let latestReport {
            if !latestReport.directoryExists {
                setTemporaryScanFeedback("尚未检测到本机「语音备忘录」目录，请先打开「语音备忘录」或开启 iCloud 同步")
            } else if totalNewlyEnqueued > 0 {
                setTemporaryScanFeedback("新发现 \(totalNewlyEnqueued) 条录音，已自动加入处理队列")
            } else if !pendingCloudRecordings.isEmpty {
                setTemporaryScanFeedback("发现 \(pendingCloudRecordings.count) 条 iCloud 录音尚未下载到本机")
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm:ss"
                let timeText = formatter.string(from: latestReport.scannedAt)
                setTemporaryScanFeedback("已是最新（本地共 \(latestReport.activeDiscoveredCount) 条音频，扫描于 \(timeText)）")
            }
        }
    }

    private func reconcileScanReport(_ report: VoiceMemosScanReport) async -> Int {
        applyScanReport(report)
        if report.directoryExists && !baselineInitialized {
            baselineInitialized = true
            try? await stateStore?.markBaselineInitialized()
        }

        var newlyEnqueued = 0
        for audio in report.discovered {
            if await ingestDiscoveredAudio(audio) {
                newlyEnqueued += 1
            }
        }

        await refreshRecordings()
        pendingCloudRecordings = filterPendingCloudRecordings(report.cloudPending)
        return newlyEnqueued
    }

    private func setTemporaryScanFeedback(_ message: String) {
        scanFeedbackResetTask?.cancel()
        lastScanFeedback = message
        scanFeedbackResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.lastScanFeedback = nil
        }
    }

    private func applyScanReport(_ report: VoiceMemosScanReport) {
        lastScanReport = report
        if hasFullDiskAccess {
            voiceMemosDirectoryStatus = report.directoryExists ? .accessible : .notFound
        }
        pendingCloudRecordings = filterPendingCloudRecordings(report.cloudPending)

        let runDir = ClerkPaths.defaultRunDirectory
        try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let logURL = runDir.appendingPathComponent("voicememos_scan.log")
        try? report.formattedDiagnosticLog().write(to: logURL, atomically: true, encoding: .utf8)
    }

    private func filterPendingCloudRecordings(_ items: [CloudPendingRecording]) -> [CloudPendingRecording] {
        let knownSourceIDs = Set(allRecordings.map { $0.sourceID.uppercased() })
        return items.filter { item in
            guard let uid = item.uniqueID?.uppercased(), !uid.isEmpty else { return true }
            return !knownSourceIDs.contains(uid)
        }
    }

    public func openVoiceMemosApp() {
        let url = URL(fileURLWithPath: "/System/Applications/VoiceMemos.app")
        NSWorkspace.shared.open(url)
    }

    public func openVoiceMemosScanLog() {
        let runDir = ClerkPaths.defaultRunDirectory
        try? FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let logURL = runDir.appendingPathComponent("voicememos_scan.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            let content = lastScanReport?.formattedDiagnosticLog() ?? "尚无扫描记录，请先点击刷新扫描。"
            try? content.write(to: logURL, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(logURL)
    }

    // MARK: - Recordings & Deliveries

    public func refreshRecordings() async {
        guard let stateStore else { return }
        do {
            let records = try await stateStore.listRecordings(limit: 500, offset: 0)
            hiddenRecordingCount = records.filter { $0.status == .hidden }.count
            let visibleRecords = records.filter { $0.status != .hidden }
            allRecordings = visibleRecords
            recentRecordings = Array(visibleRecords.filter { $0.status != .ignoredExisting }.prefix(10))

            let nonIgnoredRecords = visibleRecords.filter { $0.status != .ignoredExisting }
            var deliveryMap: [String: [DeliveryRecord]] = [:]
            for record in nonIgnoredRecords {
                let deliveries = (try? await stateStore.deliveries(forRecordingID: record.id)) ?? []
                deliveryMap[record.id] = deliveries
            }
            let summaryAvailabilityMap = await Task.detached(priority: .userInitiated) {
                Self.computeSummaryAvailability(for: nonIgnoredRecords)
            }.value
            deliveriesByRecordingID = deliveryMap
            aiSummaryAvailableByRecordingID = summaryAvailabilityMap
        } catch {
            recordError("读取录音记录失败: \(error.localizedDescription)", scope: .general)
        }
    }

    private nonisolated static func computeSummaryAvailability(for records: [RecordingRecord]) -> [String: Bool] {
        var summaryAvailabilityMap: [String: Bool] = [:]
        let artifactDecoder = JSONDecoder()
        for record in records {
            if let mdPath = record.localMarkdownPath, !mdPath.isEmpty,
               !LocalMarkdownArchive.isDialogueFilePath(mdPath) {
                if let artifactPath = record.artifactJSONPath,
                   !artifactPath.isEmpty,
                   let data = try? Data(contentsOf: URL(fileURLWithPath: artifactPath)),
                   let artifact = try? artifactDecoder.decode(MeetingArtifact.self, from: data) {
                    summaryAvailabilityMap[record.id] = artifact.hasAISummary
                } else {
                    summaryAvailabilityMap[record.id] = true
                }
            } else {
                summaryAvailabilityMap[record.id] = false
            }
        }
        return summaryAvailabilityMap
    }

    public func deleteRecordings(ids: [String], mode: RecordingDeletionMode) async {
        guard let stateStore, !ids.isEmpty else { return }
        var deletedCount = 0
        var skippedRunningCount = 0
        var deletedIDs: [String] = []

        for id in ids {
            guard let record = try? await stateStore.recording(id: id) else { continue }
            if RecordingDisplay.isInProgress(record.status) {
                skippedRunningCount += 1
                continue
            }

            // Remove the whole recording workspace directory (audio copy + summary + dialogue + debug/)
            if let mdPath = record.localMarkdownPath, !mdPath.isEmpty {
                if let workspaceDir = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: mdPath),
                   FileManager.default.fileExists(atPath: workspaceDir.path) {
                    try? FileManager.default.trashItem(at: workspaceDir, resultingItemURL: nil)
                } else {
                    if FileManager.default.fileExists(atPath: mdPath) {
                        try? FileManager.default.trashItem(at: URL(fileURLWithPath: mdPath), resultingItemURL: nil)
                    }
                    let dialogueURL = LocalMarkdownArchive.dialogueFileURL(forSummaryPath: mdPath)
                    if FileManager.default.fileExists(atPath: dialogueURL.path) {
                        try? FileManager.default.trashItem(at: dialogueURL, resultingItemURL: nil)
                    }
                }
            }
            if let initialDir = initialWorkspaceDirectoryIfExists(for: record) {
                try? FileManager.default.trashItem(at: initialDir, resultingItemURL: nil)
            }
            if let legacyDebugURL = legacyDebugDirectoryURLIfExists(for: record) {
                try? FileManager.default.trashItem(at: legacyDebugURL, resultingItemURL: nil)
            }
            if let transcriptPath = record.transcriptJSONPath, !transcriptPath.isEmpty {
                try? FileManager.default.removeItem(atPath: transcriptPath)
            }
            if let artifactPath = record.artifactJSONPath, !artifactPath.isEmpty {
                try? FileManager.default.removeItem(atPath: artifactPath)
            }

            do {
                switch mode {
                case .resetToRawUnprocessed:
                    _ = try await stateStore.resetRecordingToUnprocessed(id: id)
                case .hideFromLibrary:
                    _ = try await stateStore.hideRecording(id: id)
                }
                deletedCount += 1
                deletedIDs.append(id)
            } catch {
                recordError("删除记录失败: \(error.localizedDescription)", scope: .general)
            }
        }

        if !deletedIDs.isEmpty {
            audioPlayer.stopIfPlaying(ids: deletedIDs)
            onRecordingsDeleted?(deletedIDs)
        }

        await refreshRecordings()

        let skippedSuffix = skippedRunningCount > 0 ? "，已跳过 \(skippedRunningCount) 条处理中录音" : ""
        switch mode {
        case .resetToRawUnprocessed:
            setTemporaryScanFeedback("已从列表移出 \(deletedCount) 条记录（本地纪要与调试文件已移入废纸篓），可在「原始录音」中重新转写\(skippedSuffix)")
        case .hideFromLibrary:
            setTemporaryScanFeedback("已隐藏 \(deletedCount) 条原始录音（本地纪要与调试文件已移入废纸篓）\(skippedSuffix)")
        }
    }

    public func restoreHiddenAndRescan() async {
        guard hasFullDiskAccess, !needsOnboarding, let stateStore else { return }
        isRescanning = true
        defer { isRescanning = false }

        let source = ensureVoiceMemosSource()
        do {
            let report = try await source.rescanWithReport(emitEvents: false)
            let existingPaths = Set(report.discovered.filter { !$0.isDeleted }.map { $0.fileURL.path })
            let restored = try await stateStore.restoreHiddenRecordings(matchingPaths: existingPaths)

            applyScanReport(report)
            if report.directoryExists && !baselineInitialized {
                baselineInitialized = true
                try? await stateStore.markBaselineInitialized()
            }
            for audio in report.discovered {
                _ = await ingestDiscoveredAudio(audio)
            }

            await refreshRecordings()
            pendingCloudRecordings = filterPendingCloudRecordings(report.cloudPending)

            if restored > 0 {
                setTemporaryScanFeedback("已重新拉取，恢复 \(restored) 条已隐藏的原始录音（均为未处理状态）")
            } else {
                setTemporaryScanFeedback("已重新拉取，当前没有可恢复的已隐藏录音")
            }
        } catch {
            await handleVoiceMemosAccessError(error, actionDescription: "重新拉取失败")
        }
    }

    public func reprocessRecording(id: String, forceFresh: Bool = false) async {
        guard let coordinator else { return }
        do {
            try await coordinator.requeue(recordingID: id, forceFresh: forceFresh)
            clearError(scope: .general)
            await refreshRecordings()
        } catch {
            recordError("入队处理失败: \(error.localizedDescription)", scope: .general)
        }
    }

    public func resummarizeRecording(id: String) async {
        guard let coordinator else { return }
        do {
            try await coordinator.resummarize(recordingID: id)
            clearError(scope: .ai)
            await refreshRecordings()
        } catch {
            recordError("重新生成 AI 纪要失败: \(error.localizedDescription)", scope: .ai)
        }
    }

    public func repushRecording(id: String, providers: Set<PushProvider>? = nil) async {
        guard let coordinator else { return }
        do {
            try await coordinator.repush(recordingID: id, providers: providers)
            clearError(scope: .push)
            await refreshRecordings()
        } catch {
            recordError("重新推送失败: \(error.localizedDescription)", scope: .push)
        }
    }

    public func cancelRecording(id: String) async {
        guard let coordinator else { return }
        _ = await coordinator.cancelRecording(id: id)
        await refreshRecordings()
    }

    public func showToast(_ message: String, action: InlineToast.Action? = nil, durationSeconds: Double = 3.0) {
        toastDismissTask?.cancel()
        toastNotice = InlineToast(message: message, action: action)
        toastDismissTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(1.0, durationSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.toastNotice = nil
        }
    }

    public func dismissToast() {
        toastDismissTask?.cancel()
        toastNotice = nil
    }

    private func showPopoverNotice(_ message: String, durationSeconds: Double = 2.2) {
        popoverNoticeTask?.cancel()
        popoverStatusNotice = message
        popoverNoticeTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(1.0, durationSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.popoverStatusNotice = nil
        }
    }

    public func retryFailedDeliveries(recordingID: String) async {
        await reprocessRecording(id: recordingID, forceFresh: false)
    }

    public func previewRecording(_ record: RecordingRecord, preferredTab: MarkdownPreviewTab? = nil) {
        if let onOpenMarkdownPreview {
            onOpenMarkdownPreview(record, preferredTab)
            return
        }
        openDefaultExternalMarkdown(for: record)
    }

    public func openDefaultExternalMarkdown(for record: RecordingRecord) {
        if let summaryPath = summaryMarkdownPath(for: record) {
            openLocalMarkdown(path: summaryPath)
        } else if let dialoguePath = dialogueMarkdownPath(for: record) {
            openLocalMarkdown(path: dialoguePath)
        }
    }

    public func copyRichMarkdownToClipboard(_ markdown: String) {
        let html = MarkdownHTMLRenderer.renderClipboardHTMLFragment(markdown: markdown)
        let plainText = MarkdownHTMLRenderer.renderPlainText(markdown: markdown)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(html, forType: .html)
        item.setString(plainText, forType: .string)
        pasteboard.writeObjects([item])
    }

    public func workspaceAudioFallbackURL(for record: RecordingRecord) -> URL? {
        guard let workspace = workspaceDirectoryURL(for: record) else { return nil }
        let exts: Set<String> = ["m4a", "wav", "mp3", "caf", "aac"]
        guard let files = try? FileManager.default.contentsOfDirectory(at: workspace, includingPropertiesForKeys: nil) else {
            return nil
        }
        return files.first(where: { exts.contains($0.pathExtension.lowercased()) })
    }

    public func openLocalMarkdown(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

    public func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openArchiveDirectory() {
        let path = config.localArchiveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(fileURLWithPath: path.isEmpty ? ClerkPaths.defaultArchiveDirectory.path : path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    public func openLocalDirectoryPushFolder() {
        let rawPath = config.localDirectoryPush.directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return }
        if let validationError = LocalDirectoryArchive.validateTargetPath(rawPath, againstArchiveRoot: config.localArchiveDirectory) {
            recordError(validationError, scope: .push)
            return
        }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch {
            recordError("无法打开目标目录: \(error.localizedDescription)", scope: .push)
        }
    }

    public func openDebugDirectory() {
        let path = config.localArchiveDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = path.isEmpty ? ClerkPaths.defaultArchiveDirectory.path : path
        let expanded = (rawPath as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true).appendingPathComponent("_debug", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    public func dialogueMarkdownPath(for record: RecordingRecord) -> String? {
        guard let mdPath = record.localMarkdownPath, !mdPath.isEmpty else { return nil }
        if LocalMarkdownArchive.isDialogueFilePath(mdPath) {
            return FileManager.default.fileExists(atPath: mdPath) ? mdPath : nil
        }
        let url = LocalMarkdownArchive.dialogueFileURL(forSummaryPath: mdPath)
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    public func summaryMarkdownPath(for record: RecordingRecord) -> String? {
        guard let mdPath = record.localMarkdownPath,
              !mdPath.isEmpty,
              !LocalMarkdownArchive.isDialogueFilePath(mdPath),
              aiSummaryAvailableByRecordingID[record.id] ?? true,
              FileManager.default.fileExists(atPath: mdPath) else {
            return nil
        }
        return mdPath
    }

    public func workspaceDirectoryURL(for record: RecordingRecord) -> URL? {
        if let mdPath = record.localMarkdownPath, !mdPath.isEmpty {
            if let workspaceDir = LocalMarkdownArchive.workspaceDirectoryURL(forSummaryPath: mdPath),
               FileManager.default.fileExists(atPath: workspaceDir.path) {
                return workspaceDir
            }
            if FileManager.default.fileExists(atPath: mdPath) {
                return URL(fileURLWithPath: mdPath).deletingLastPathComponent()
            }
        }
        if let summaryTitle = record.summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summaryTitle.isEmpty {
            let preferredTitle = RecordingTitleHelper.preferredArchiveTitle(
                summaryTitle: summaryTitle,
                sourceTitle: record.title,
                recordedAt: record.recordedAt
            )
            let archiveRoot = PipelineCoordinator.resolvedArchiveRoot(config: config)
            let summaryDir = LocalMarkdownArchive.workspaceDirectoryURL(
                baseDirectory: archiveRoot,
                archiveTitle: preferredTitle,
                recordedAt: record.recordedAt
            )
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: summaryDir.path, isDirectory: &isDir), isDir.boolValue {
                return summaryDir
            }
        }
        return initialWorkspaceDirectoryIfExists(for: record)
    }

    public func openWorkspaceDirectory(for record: RecordingRecord) {
        if let dir = workspaceDirectoryURL(for: record) {
            NSWorkspace.shared.open(dir)
        } else if let mdPath = record.localMarkdownPath, !mdPath.isEmpty {
            revealInFinder(path: mdPath)
        }
    }

    private func initialWorkspaceDirectoryIfExists(for record: RecordingRecord) -> URL? {
        let fallback = URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
        let dir = PipelineCoordinator.makeInitialWorkspaceDirectoryURL(config: config, record: record, fallbackTitle: fallback)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return dir
    }

    private func legacyDebugDirectoryURLIfExists(for record: RecordingRecord) -> URL? {
        let fallback = URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
        let dir = PipelineCoordinator.makeLegacyDebugDirectoryURL(config: config, record: record, fallbackTitle: fallback)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return dir
    }

    public func debugDirectoryURL(for record: RecordingRecord) -> URL? {
        if let workspace = workspaceDirectoryURL(for: record) {
            let debugDir = workspace.appendingPathComponent("debug", isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: debugDir.path, isDirectory: &isDir), isDir.boolValue {
                return debugDir
            }
        }
        return legacyDebugDirectoryURLIfExists(for: record)
    }

    public func openFeishuDoc(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        NSWorkspace.shared.open(url)
    }

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public func dismissError() {
        clearAllRuntimeErrors()
    }

    public func deliveries(for recordingID: String) -> [DeliveryRecord] {
        deliveriesByRecordingID[recordingID] ?? []
    }

    public func pushDocURL(for recordingID: String) -> String? {
        deliveriesByRecordingID[recordingID]?
            .first(where: { delivery in
                guard delivery.channelType == .archive,
                      delivery.channelID == "feishu_doc",
                      delivery.status == .success,
                      let url = delivery.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !url.isEmpty else {
                    return false
                }
                return true
            })?
            .externalURL
    }

    public func exportedLocalFilePath(for recordingID: String) -> String? {
        deliveriesByRecordingID[recordingID]?
            .first(where: { delivery in
                guard delivery.channelType == .archive,
                      delivery.channelID == LocalDirectoryArchive.channelID,
                      delivery.status == .success,
                      let path = delivery.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !path.isEmpty else {
                    return false
                }
                return true
            })?
            .externalURL
    }

    public func feishuDocURL(for recordingID: String) -> String? {
        pushDocURL(for: recordingID)
    }

    public func openPushDoc(urlString: String) {
        openFeishuDoc(urlString: urlString)
    }

    public func hasFailedDelivery(for recordingID: String) -> Bool {
        deliveriesByRecordingID[recordingID]?.contains(where: { $0.status == .failed }) ?? false
    }

    // MARK: - Config, Auto-Save & Secrets

    public func autoSaveNow() {
        guard hasFinishedInitialBootstrap, !needsOnboarding, hasUnsavedSettingsChanges else { return }
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            await self?.saveConfig()
        }
    }

    public func flushAutoSave() async {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        guard hasFinishedInitialBootstrap, !needsOnboarding, hasUnsavedSettingsChanges else { return }
        await saveConfig()
    }

    @discardableResult
    public func saveConfig() async -> Bool {
        saveStatusResetTask?.cancel()
        saveStatus = .saving
        aiAPIKeysByProvider[config.ai.provider] = aiAPIKey
        if !isRemoteAIConnectionVerified {
            verifiedAIConnectionSignatures.removeValue(forKey: config.ai.provider)
        }
        config.ai.syncCurrentProviderProfile(isVerified: isRemoteAIConnectionVerified)
        if verifiedLocalAgentSignature != currentLocalAgentSignature || localAgentDetectedPath == nil {
            if config.ai.executionMode == .localAgent && !isLocalAgentConnectionVerified {
                config.ai.localAgent.isConnectionVerified = false
            }
        }
        do {
            try await configStore.save(config)
            for preset in AIProviderPreset.allCases {
                let rawKey = aiAPIKeysByProvider[preset] ?? ""
                if rawKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? await secretStore.delete(SecretKeys.aiAPIKey(for: preset))
                } else {
                    try await secretStore.set(rawKey, for: SecretKeys.aiAPIKey(for: preset))
                }
            }
            if aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await secretStore.delete(SecretKeys.aiAPIKey)
            } else {
                try await secretStore.set(aiAPIKey, for: SecretKeys.aiAPIKey)
            }

            if feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? await secretStore.delete(SecretKeys.feishuAppSecret)
            } else {
                try await secretStore.set(feishuAppSecret, for: SecretKeys.feishuAppSecret)
            }

            savedSettingsSnapshot = currentSettingsSnapshot

            try? loginItemManager.setEnabled(config.launchAtLogin)
            await powerManager.setMode(config.powerMode)
            await workerManager?.updateConfiguration(
                memoryMode: mapMemoryMode(config.workerMemoryMode),
                externalSocketPath: config.externalWorkerSocketPath
            )

            let signature = currentPipelineSignature()
            if signature != lastPipelineSignature {
                lastPipelineSignature = signature
                if activeProgress == nil {
                    await rebuildPipeline()
                    pendingPipelineRebuild = false
                } else {
                    pendingPipelineRebuild = true
                }
            }

            if lastErrorScope == .general {
                lastError = nil
                lastErrorScope = nil
            }
            if signature != lastPipelineSignature {
                clearError(scope: .push)
            }
            saveStatus = .saved
            saveStatusResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if self?.saveStatus == .saved {
                    self?.saveStatus = .idle
                }
            }
            return true
        } catch {
            let message = "保存设置失败: \(error.localizedDescription)"
            recordError(message, scope: .general)
            saveStatus = .failed(error.localizedDescription)
            return false
        }
    }

    private func currentPipelineSignature() -> String {
        [
            config.localArchiveDirectory,
            String(config.feishu.enabled),
            config.feishu.appID,
            feishuAppSecret,
            config.feishu.rootFolderToken,
            config.feishu.receiveID,
            config.feishu.receiveIDType.rawValue,
            String(config.localDirectoryPush.enabled),
            config.localDirectoryPush.directoryPath,
            config.externalWorkerSocketPath ?? "",
            String(describing: config.workerMemoryMode),
        ].joined(separator: "|")
    }

    // MARK: - Connection Tests

    public func testAIConnection() async {
        isTestingAI = true
        aiTestResult = nil
        defer { isTestingAI = false }

        if config.ai.executionMode == .localAgent {
            localAgentTerminalFeedback = nil
            await refreshLocalAgentDetection(includeModelCatalog: false)
            guard let executablePath = localAgentDetectedPath else {
                config.ai.localAgent.isConnectionVerified = false
                verifiedLocalAgentSignature = nil
                aiTestResult = "连接失败: 未检测到 \(config.ai.localAgent.provider.displayName) CLI"
                return
            }

            let processor = LocalAgentPostProcessor(
                config: config.ai.localAgent,
                summaryPrompt: config.ai.effectiveSummaryPrompt,
                domainGlossary: config.ai.domainGlossary,
                resolvedExecutableOverride: executablePath
            )
            do {
                let outcome = try await processor.testConnection()
                let versionText = outcome.version ?? localAgentDetectedVersion ?? config.ai.localAgent.provider.binaryName
                if let version = outcome.version {
                    localAgentDetectedVersion = version
                }
                config.ai.localAgent.isConnectionVerified = true
                verifiedLocalAgentSignature = currentLocalAgentSignature
                config.localOnlyMode = false
                let elapsedSeconds = String(format: "%.1f", Double(outcome.durationMs) / 1000.0)
                aiTestResult = "连接成功（\(config.ai.localAgent.provider.displayName) \(versionText) · \(elapsedSeconds)s），已默认启用 AI 纪要"
                if !needsOnboarding {
                    await saveConfig()
                }
            } catch {
                config.ai.localAgent.isConnectionVerified = false
                verifiedLocalAgentSignature = nil
                aiTestResult = "连接失败: \(error.localizedDescription)"
            }
            return
        }

        let trimmedURL = config.ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let baseURL = URL(string: trimmedURL),
              let scheme = baseURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              baseURL.host != nil else {
            aiTestResult = "连接失败: Base URL 无效"
            return
        }
        let key = aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            aiTestResult = "连接失败: 请先填写 API Key"
            return
        }
        let model = config.ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            aiTestResult = "连接失败: 请先填写模型名称"
            return
        }

        let signature = currentAIConnectionSignature
        let client = OpenAICompatibleClient(
            baseURL: baseURL,
            apiKey: key,
            model: model
        )
        do {
            try await client.testConnection()
            verifiedAIConnectionSignatures[config.ai.provider] = signature
            aiAPIKeysByProvider[config.ai.provider] = aiAPIKey
            config.ai.syncCurrentProviderProfile(isVerified: true)
            config.localOnlyMode = false
            aiTestResult = "连接成功，已默认启用 AI 纪要"
            if !needsOnboarding {
                await saveConfig()
            }
        } catch {
            aiTestResult = "连接失败: \(error.localizedDescription)"
        }
    }

    public func sendTestFeishuMessage() async {
        isTestingFeishu = true
        feishuTestResult = nil
        defer { isTestingFeishu = false }

        let appID = config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let receiveID = config.feishu.receiveID.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !appID.isEmpty, !secret.isEmpty, !receiveID.isEmpty else {
            feishuTestResult = "发送失败: 请填写 App ID、App Secret 与接收目标 ID"
            return
        }

        let authClient = FeishuAuthClient(appID: appID, appSecret: secret)
        let notifier = FeishuBotCardNotifier(
            authClient: authClient,
            receiveID: receiveID,
            receiveIDType: config.feishu.receiveIDType
        )
        do {
            try await notifier.sendTest()
            feishuTestResult = "测试消息发送成功"
            clearError(scope: .push)
        } catch {
            feishuTestResult = "发送失败: \(error.localizedDescription)"
        }
    }

    // MARK: - Feishu Setup Helpers

    public func openFeishuOpenPlatform() {
        NSWorkspace.shared.open(FeishuSetupHelper.openPlatformURL)
    }

    public func copyFeishuPermissionsJSON() {
        copyToClipboard(FeishuSetupHelper.requiredPermissionsJSON)
    }

    public func verifyFeishuCredentials() async {
        isVerifyingFeishu = true
        feishuVerifyResult = nil
        feishuCredentialsVerified = false
        defer { isVerifyingFeishu = false }

        let appID = config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secret.isEmpty else {
            feishuVerifyResult = "请先填写 App ID 与 App Secret"
            return
        }

        let helper = FeishuSetupHelper(authClient: FeishuAuthClient(appID: appID, appSecret: secret))
        do {
            try await helper.verifyCredentials()
            feishuCredentialsVerified = true
            feishuVerifyResult = "凭证验证成功 ✓"
        } catch {
            feishuVerifyResult = "验证失败: \(error.localizedDescription)"
        }
    }

    public func lookupFeishuUser(identifier: String) async {
        isLookingUpFeishuUser = true
        feishuUserLookupResult = nil
        defer { isLookingUpFeishuUser = false }

        let appID = config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secret.isEmpty else {
            feishuUserLookupResult = "请先填写 App ID 与 App Secret"
            return
        }

        let helper = FeishuSetupHelper(authClient: FeishuAuthClient(appID: appID, appSecret: secret))
        do {
            let user = try await helper.lookupUserOpenID(identifier: identifier)
            config.feishu.receiveIDType = .openID
            config.feishu.receiveID = user.openID
            feishuUserLookupResult = "已匹配并填入 open_id: \(user.openID)"
            autoSaveNow()
        } catch {
            feishuUserLookupResult = error.localizedDescription
        }
    }

    public func loadFeishuBotChats() async {
        isLoadingFeishuChats = true
        feishuChatsError = nil
        defer { isLoadingFeishuChats = false }

        let appID = config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secret.isEmpty else {
            feishuChatsError = "请先填写 App ID 与 App Secret"
            return
        }

        let helper = FeishuSetupHelper(authClient: FeishuAuthClient(appID: appID, appSecret: secret))
        do {
            let chats = try await helper.listBotChats()
            feishuBotChats = chats
            if chats.isEmpty {
                feishuChatsError = "机器人尚未加入任何群聊，请先在飞书群中添加该机器人。"
            } else if config.feishu.receiveID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                config.feishu.receiveIDType = .chatID
                config.feishu.receiveID = chats[0].id
                autoSaveNow()
            }
        } catch {
            feishuChatsError = "拉取群聊失败: \(error.localizedDescription)"
        }
    }

    public func autoSetupFeishuArchiveFolder() async {
        isSettingUpFeishuFolder = true
        feishuFolderSetupResult = nil
        defer { isSettingUpFeishuFolder = false }

        let appID = config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !secret.isEmpty else {
            feishuFolderSetupResult = "请先填写 App ID 与 App Secret"
            return
        }

        let helper = FeishuSetupHelper(authClient: FeishuAuthClient(appID: appID, appSecret: secret))
        let target = config.feishu.receiveID.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result = try await helper.setupArchiveFolder(
                folderName: FeishuSetupHelper.defaultArchiveFolderName,
                shareWithReceiveID: target.isEmpty ? nil : target,
                receiveIDType: config.feishu.receiveIDType
            )
            config.feishu.rootFolderToken = result.folderToken
            feishuCreatedFolderURL = result.folderURL
            clearError(scope: .push)
            autoSaveNow()

            let actionText = result.createdNew ? "已创建「\(result.folderName)」目录" : "已关联现有「\(result.folderName)」目录"
            if result.sharedWithTarget {
                feishuFolderSetupResult = "\(actionText)并已为您开通可管理权限 ✓"
            } else if let warning = result.shareWarning {
                feishuFolderSetupResult = "\(actionText)（自动授权未成功：\(warning)）"
            } else {
                feishuFolderSetupResult = "\(actionText)（填入接收目标后可再点一次自动授权）"
            }
        } catch {
            feishuFolderSetupResult = "创建失败: \(error.localizedDescription)"
        }
    }

    // MARK: - Models

    public func refreshModelStatus() async {
        modelStatus = await modelManager.status()
        for spec in ModelManager.userManagedSpecs {
            if modelStatus.models[spec.id] == true {
                modelErrors.removeValue(forKey: spec.id)
            } else if activeDownloadTasks[spec.id] == nil,
                      let issue = modelManager.validationIssue(for: spec.id) {
                modelErrors[spec.id] = issue
            }
        }
        detectedLocalModelCaches = await modelManager.detectMissingLocalCachedModels()
    }

    public func downloadModel(_ spec: ModelArtifactSpec) async {
        guard activeDownloadTasks[spec.id] == nil else { return }
        modelErrors.removeValue(forKey: spec.id)
        lastError = nil
        modelDownloadProgress[spec.id] = 0
        modelDownloadSpeed[spec.id] = 0
        modelDownloadSource.removeValue(forKey: spec.id)
        let mirrorChain = config.effectiveModelMirrorFallbackChain
        let primaryMirror = mirrorChain.first
        let fallbackMirrors = Array(mirrorChain.dropFirst())

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeDownloadTasks.removeValue(forKey: spec.id)
                self.modelDownloadSpeed.removeValue(forKey: spec.id)
                self.modelDownloadSource.removeValue(forKey: spec.id)
            }
            do {
                for try await progress in self.modelManager.downloadModel(
                    spec,
                    mirrorBaseURL: primaryMirror,
                    fallbackMirrorBaseURLs: fallbackMirrors
                ) {
                    if Task.isCancelled { break }
                    self.modelDownloadProgress[spec.id] = progress.fractionCompleted
                    self.modelDownloadSpeed[spec.id] = progress.bytesPerSecond
                    if let sourceName = progress.activeSourceName {
                        self.modelDownloadSource[spec.id] = sourceName
                    }
                }
                if !Task.isCancelled {
                    self.modelDownloadProgress[spec.id] = 1.0
                    await self.refreshModelStatus()
                }
            } catch is CancellationError {
                // Keep .part file for resume
            } catch {
                self.modelErrors[spec.id] = error.localizedDescription
                self.recordError("模型下载失败 (\(spec.name)): \(error.localizedDescription)", scope: .general)
            }
        }
        activeDownloadTasks[spec.id] = task
        await task.value
    }

    public func cancelDownload(modelID: String) {
        activeDownloadTasks[modelID]?.cancel()
        activeDownloadTasks.removeValue(forKey: modelID)
        modelDownloadSpeed.removeValue(forKey: modelID)
        modelDownloadSource.removeValue(forKey: modelID)
    }

    public func importModel(spec: ModelArtifactSpec, from url: URL) async {
        modelErrors.removeValue(forKey: spec.id)
        do {
            try await modelManager.importModel(id: spec.id, from: url)
            lastError = nil
            await refreshModelStatus()
        } catch {
            modelErrors[spec.id] = error.localizedDescription
            recordError("模型导入失败 (\(spec.name)): \(error.localizedDescription)", scope: .general)
        }
    }

    public func importDetectedLocalCache(for spec: ModelArtifactSpec) async {
        guard let detected = detectedLocalModelCaches[spec.id], !isImportingDetectedModels else { return }
        isImportingDetectedModels = true
        defer { isImportingDetectedModels = false }
        await importModel(spec: spec, from: detected.directoryURL)
    }

    public func importAllDetectedLocalCaches() async {
        guard !isImportingDetectedModels else { return }
        isImportingDetectedModels = true
        defer { isImportingDetectedModels = false }
        for spec in ModelManager.userManagedSpecs where modelStatus.models[spec.id] != true {
            guard let detected = detectedLocalModelCaches[spec.id] else { continue }
            await importModel(spec: spec, from: detected.directoryURL)
        }
    }

    public var areUserManagedModelsReady: Bool {
        ModelManager.userManagedSpecs.allSatisfy { modelStatus.models[$0.id] == true }
    }

    public func downloadAllMissingModels() async {
        lastError = nil
        for spec in ModelManager.userManagedSpecs where modelStatus.models[spec.id] != true {
            await downloadModel(spec)
            if lastError != nil {
                break
            }
        }
    }

    // MARK: - Diagnostics

    private func redactDiagnosticLine(_ line: String) -> String {
        var result = line
        let home = NSHomeDirectory()
        if !home.isEmpty {
            let normalizedHome = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
            result = result.replacingOccurrences(of: normalizedHome, with: "~")
        }
        if let bearerRegex = try? NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9._\-]+"#) {
            let range = NSRange(result.startIndex ..< result.endIndex, in: result)
            result = bearerRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "Bearer ***REDACTED***")
        }
        if let skRegex = try? NSRegularExpression(pattern: #"\bsk-[A-Za-z0-9_\-]{8,}"#) {
            let range = NSRange(result.startIndex ..< result.endIndex, in: result)
            result = skRegex.stringByReplacingMatches(in: result, range: range, withTemplate: "sk-***REDACTED***")
        }
        return result
    }

    public func exportRedactedDiagnostics() async {
        var lines: [String] = [
            "Clerk Diagnostic Report",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "FDA Granted: \(hasFullDiskAccess)",
            "FDA Status: \(fullDiskAccessStatus.rawValue)",
            "Voice Memos Directory Status: \(voiceMemosDirectoryStatus.rawValue)",
            "Matched Permission Probe: \(matchedPermissionProbePath.map { redactDiagnosticLine($0) } ?? "<none>")",
            "Baseline Initialized: \(baselineInitialized)",
            "Baseline Deferred Cutoff: \(baselineDeferredCutoffDate.map { ISO8601DateFormatter().string(from: $0) } ?? "<none>")",
            "Onboarding Completed: \(hasCompletedOnboardingWizard)",
            "Watching: \(isWatching), Paused: \(isPaused)",
            "Power Mode: \(config.powerMode.rawValue)",
            "Local Only Mode: \(config.localOnlyMode)",
            "AI Base URL: \(config.ai.baseURL)",
            "AI Model: \(config.ai.model)",
            "AI API Key: \(aiAPIKey.isEmpty ? "<empty>" : "***REDACTED***")",
            "Enabled Push Providers: \(config.enabledPushProviders.map(\.rawValue).joined(separator: ", "))",
            "Feishu Enabled: \(config.feishu.enabled)",
            "Local Directory Push Enabled: \(config.localDirectoryPush.enabled)",
            "Feishu App ID: \(config.feishu.appID.isEmpty ? "<empty>" : redactToken(config.feishu.appID))",
            "Feishu App Secret: \(feishuAppSecret.isEmpty ? "<empty>" : "***REDACTED***")",
            "Feishu Root Folder: \(config.feishu.rootFolderToken.isEmpty ? "<empty>" : redactToken(config.feishu.rootFolderToken))",
            "Models Ready: \(modelStatus.ready)",
            "Recent Recordings Count: \(allRecordings.count)",
            "",
            "--- Recent Recordings ---",
        ]

        for rec in allRecordings.prefix(30) {
            let err = rec.errorMessage.map { " error=\(redactDiagnosticLine($0))" } ?? ""
            lines.append("[\(rec.status.rawValue)] id=\(rec.id) attempts=\(rec.attemptCount)\(err)")
        }

        if let lastScanReport {
            lines.append("")
            lines.append("--- Voice Memos Scan Report ---")
            lines.append(lastScanReport.formattedRedactedDiagnosticLog())
        }

        let workerLogURL = ClerkPaths.defaultRunDirectory.appendingPathComponent("worker.log")
        if let logData = try? Data(contentsOf: workerLogURL),
           let logText = String(data: logData, encoding: .utf8),
           !logText.isEmpty {
            let tailLines = logText
                .components(separatedBy: .newlines)
                .suffix(20)
                .map { redactDiagnosticLine($0) }
            lines.append("")
            lines.append("--- Worker Log Tail ---")
            lines.append(contentsOf: tailLines)
        }

        let content = lines.joined(separator: "\n")
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "clerk-diagnostics-redacted.txt"
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Private Wiring

    private func ensureVoiceMemosSource() -> VoiceMemosSource {
        if let existing = voiceMemosSource {
            return existing
        }
        let source = VoiceMemosSource()
        voiceMemosSource = source
        return source
    }

    private func rebuildPipeline() async {
        guard let stateStore else { return }

        let worker = WorkerProcessManager(
            socketPath: config.workerSocketPath,
            externalSocketPath: config.externalWorkerSocketPath,
            memoryMode: mapMemoryMode(config.workerMemoryMode)
        )
        workerManager = worker

        let postProcessor = DynamicPostProcessor(
            configProvider: { [weak self] in
                await MainActor.run {
                    self?.savedSettingsSnapshot?.config ?? self?.config ?? ClerkConfig()
                }
            },
            secretStore: secretStore
        )

        var archives: [any ArchiveTarget] = [
            LocalMarkdownArchive(baseDirectoryPath: config.localArchiveDirectory),
        ]
        var notifiers: [any Notifier] = []

        let feishuSecret = feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if config.feishu.enabled,
           !config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !feishuSecret.isEmpty {
            let authClient = FeishuAuthClient(appID: config.feishu.appID, appSecret: feishuSecret)
            let folderToken = FeishuSetupHelper.normalizeArchiveTargetInput(config.feishu.rootFolderToken)
            if !folderToken.isEmpty {
                archives.append(FeishuDocArchive(
                    authClient: authClient,
                    rootFolderToken: folderToken,
                    cacheLookup: { key in
                        try? await stateStore.getAppState(key: key)
                    },
                    cacheStore: { key, value in
                        try? await stateStore.setAppState(key: key, value: value)
                    }
                ))
            }
            if !config.feishu.receiveID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                notifiers.append(FeishuBotCardNotifier(
                    authClient: authClient,
                    receiveID: config.feishu.receiveID,
                    receiveIDType: config.feishu.receiveIDType
                ))
            }
        }

        if config.localDirectoryPush.enabled,
           !config.localDirectoryPush.directoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            archives.append(LocalDirectoryArchive(
                targetDirectoryPath: config.localDirectoryPush.directoryPath,
                excludedArchiveRootPath: config.localArchiveDirectory
            ))
        }

        let stabilizer = fileStabilizer
        let newCoordinator = PipelineCoordinator(
            stateStore: stateStore,
            configProvider: { [weak self] in
                await MainActor.run {
                    self?.savedSettingsSnapshot?.config ?? self?.config ?? ClerkConfig()
                }
            },
            normalizer: normalizer,
            workerClient: worker,
            postProcessor: postProcessor,
            archiveTargets: archives,
            notifiers: notifiers,
            stabilizer: { url in
                _ = try await stabilizer.waitUntilStable(url: url)
            },
            onActiveCountChanged: { [weak self] count in
                guard let self else { return }
                await self.powerManager.setActiveJobCount(count)
            }
        )
        coordinator = newCoordinator

        progressTask?.cancel()
        progressTask = Task { [weak self] in
            let stream = await newCoordinator.progressStream()
            for await snapshot in stream {
                guard !Task.isCancelled else { break }
                await self?.handleProgress(snapshot)
            }
        }
    }

    private func handleProgress(_ snapshot: PipelineProgressSnapshot) async {
        switch snapshot.status {
        case .done:
            if activeProgress?.recordingID == snapshot.recordingID {
                activeProgress = nil
            }
            switch snapshot.notice {
            case .resummarizedLocalOnly:
                clearError(scope: .ai)
            case .repushed, .repushedProviders:
                clearError(scope: .push)
            case .restoredPrevious:
                break
            case nil:
                clearError(scope: .ai)
                clearError(scope: .push)
                clearError(scope: .general)
            }
            await refreshRecordings()
            if let notice = snapshot.notice {
                switch notice {
                case .restoredPrevious:
                    showToast("已取消，原结果未受影响")
                    showPopoverNotice("已取消，原结果未受影响")
                case .resummarizedLocalOnly:
                    showToast(
                        "纪要已更新，未自动推送",
                        action: hasAnyConfiguredPushProvider ? .pushToExternal(recordingID: snapshot.recordingID) : nil,
                        durationSeconds: 4.5
                    )
                case .repushed:
                    let configured = configuredPushProviders
                    if configured == [.localDirectory] {
                        showToast(
                            "已导出到本地目录",
                            action: exportedLocalFilePath(for: snapshot.recordingID) != nil ? .revealLocalExport(recordingID: snapshot.recordingID) : nil,
                            durationSeconds: 4.0
                        )
                    } else if configured == [.feishu] {
                        showToast(
                            "已推送到飞书",
                            action: pushDocURL(for: snapshot.recordingID) != nil ? .openFeishuDoc(recordingID: snapshot.recordingID) : nil,
                            durationSeconds: 4.0
                        )
                    } else {
                        showToast("已完成推送", durationSeconds: 4.0)
                    }
                case let .repushedProviders(providers):
                    if providers == [.feishu] {
                        showToast(
                            "已推送到飞书",
                            action: pushDocURL(for: snapshot.recordingID) != nil ? .openFeishuDoc(recordingID: snapshot.recordingID) : nil,
                            durationSeconds: 4.0
                        )
                    } else if providers == [.localDirectory] {
                        showToast(
                            "已导出到本地目录",
                            action: exportedLocalFilePath(for: snapshot.recordingID) != nil ? .revealLocalExport(recordingID: snapshot.recordingID) : nil,
                            durationSeconds: 4.0
                        )
                    } else {
                        showToast("已完成推送", durationSeconds: 4.0)
                    }
                }
            }
            if pendingPipelineRebuild {
                pendingPipelineRebuild = false
                await rebuildPipeline()
            }
        case .cancelled:
            if activeProgress?.recordingID == snapshot.recordingID {
                activeProgress = nil
            }
            await refreshRecordings()
            if pendingPipelineRebuild {
                pendingPipelineRebuild = false
                await rebuildPipeline()
            }
        case .failed:
            if activeProgress?.recordingID == snapshot.recordingID {
                activeProgress = nil
            }
            let message = snapshot.message ?? "处理失败"
            let scope: AppErrorScope
            switch snapshot.failedStage {
            case .archiving, .notifying:
                scope = .push
            case .summarizing:
                scope = .ai
            default:
                scope = .general
            }
            recordError(message, scope: scope)
            await refreshRecordings()
            if pendingPipelineRebuild {
                pendingPipelineRebuild = false
                await rebuildPipeline()
            }
        default:
            activeProgress = snapshot
            if let idx = allRecordings.firstIndex(where: { $0.id == snapshot.recordingID }) {
                allRecordings[idx].status = snapshot.status
            }
            if let idx = recentRecordings.firstIndex(where: { $0.id == snapshot.recordingID }) {
                recentRecordings[idx].status = snapshot.status
            }
        }
    }

    private func mapMemoryMode(_ mode: WorkerMemoryMode) -> WorkerProcessManager.MemoryMode {
        switch mode {
        case let .lazyIdleExit(timeoutSeconds):
            return .lazyIdleExit(timeoutSeconds: TimeInterval(timeoutSeconds))
        case .alwaysResident:
            return .alwaysResident
        }
    }

    private func redactToken(_ value: String) -> String {
        guard value.count > 6 else { return "***" }
        let prefix = value.prefix(3)
        let suffix = value.suffix(3)
        return "\(prefix)***\(suffix)"
    }
}
