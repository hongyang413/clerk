import Foundation

public enum ModelMirrorPreset: String, Codable, Sendable, CaseIterable {
    case modelScope = "modelscope"
    case hfMirror = "hf_mirror"
    case huggingFace = "huggingface"
    case custom = "custom"
}

public enum PowerMode: String, Codable, Sendable, CaseIterable {
    case realtimeAlwaysOn = "realtime_always_on"
    case powerSavingWakeRescan = "power_saving_wake_rescan"
}

public enum WorkerMemoryMode: Codable, Sendable, Equatable {
    case lazyIdleExit(timeoutSeconds: Int)
    case alwaysResident

    enum CodingKeys: String, CodingKey {
        case mode
        case timeoutSeconds = "timeout_seconds"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let mode = try container.decode(String.self, forKey: .mode)
        switch mode {
        case "lazy_idle_exit":
            let timeout = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 600
            self = .lazyIdleExit(timeoutSeconds: timeout)
        case "always_resident":
            self = .alwaysResident
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .mode,
                in: container,
                debugDescription: "Unknown WorkerMemoryMode: \(mode)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .lazyIdleExit(timeoutSeconds):
            try container.encode("lazy_idle_exit", forKey: .mode)
            try container.encode(timeoutSeconds, forKey: .timeoutSeconds)
        case .alwaysResident:
            try container.encode("always_resident", forKey: .mode)
        }
    }
}

public enum FeishuReceiveIDType: String, Codable, Sendable, CaseIterable {
    case openID = "open_id"
    case chatID = "chat_id"
}

public enum PushProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case localDirectory = "local_directory"
    case feishu = "feishu"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .feishu:
            return "飞书"
        case .localDirectory:
            return "本地目录"
        }
    }
}

public struct LocalDirectoryPushConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var directoryPath: String

    enum CodingKeys: String, CodingKey {
        case enabled
        case directoryPath
    }

    public init(
        enabled: Bool = false,
        directoryPath: String = ""
    ) {
        self.enabled = enabled
        self.directoryPath = directoryPath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LocalDirectoryPushConfig()
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        self.directoryPath = try container.decodeIfPresent(String.self, forKey: .directoryPath) ?? defaults.directoryPath
    }
}

public enum DefaultAIPrompts {
    public static let dialogueOrganizationInstructions = """
    你是一位专业的录音转写精校专家。请将本段原始语音转写（带 `S0`、`S1`... 短说话人编号与时间戳）校对整理为干净、准确、可读的「对话实录」，**严禁做总结、改写立场或压缩业务细节**。

    精校规则：
    1. 完整通读本段原文后再逐轮校对，不得跳读或凭局部猜测。
    2. 说话人识别与声纹纠偏线索：根据称呼、自称、话题归属和主导权判断各短编号角色线索；若发现同一人的连续长段发言疑似被误拆分到多个短编号，在线索区明确说明疑似归并关系及依据。正文严格保留原始短编号 `@S0[MM:SS-MM:SS]:`，不要在此处展开长角色名。
    3. 碎片合并与去噪：将同一说话人连续断句、碎句合并为通顺段落；剔除口语卡顿、无意义重复词和单独语气词（如“嗯、啊、那个”）；保留有明确表态意义的回应（确认、反对、补充）。
    4. 基于上下文的 ASR 错别字纠偏：先识别行业、产品与技术语境，修正明显同音错字、英文缩写误写及专有名词误差，在线索区记录 `误识别词->正确词`。**严禁擅自替换已是标准领域的专业术语或产品/项目专有名词**；发音含糊无法确认处保留原意或用括号简要标注，严禁脑补或篡改观点。
    5. 只输出「谁在什么时间说了什么事」，不做主题分章、不做摘要总结。
    """

    public static let summarySynthesisInstructions = """
    你是一位专业的会议纪要专家。请基于已经精校完成、说话人已归并的干净对话实录，生成高质量、结构化的「会议总结」。

    要求如下：
    1. category：根据说话人数、时长与内容归类为 personalNote / oneOnOne / meeting / lecture。
    2. title：简明扼要的中文标题（不超过 30 字），概括核心主题，不要包含日期或“录音”等无意义前缀。
    3. keyTopics：提取 3~8 个核心关键词或议题标签。
    4. summary：按议题提炼 3~6 条可快速阅读的核心结论、重要背景、分歧点与关键数字/比例/边界条件，严禁空洞概括或虚构原文不存在的事实。**每条编号结论单独占一行（使用 `\\n` 换行分隔），不要挤在同一行**。
    5. actionItems：提取明确可执行的待办事项（Action Items），尽量补全 owner（责任人）与 due（时间节点），未提及填 null。
    6. decisions：提炼已达成的明确结论、原则或共识。
    7. discussionMarkdown（主题讨论精要）：
       - 按时间顺序与**讨论主题**划分章节，使用 `### 1. 议题标题 [MM:SS - MM:SS]` 格式。
       - 若会议中途发生明显阶段切换（如领导离场后团队复盘、切换议题），需单独分章并在标题中标明。
       - **这不是全文转写流水账，而是经过结构化总结的内容**：用简洁的要点列表、小标题、关键案例/类比、分歧点和结论呈现各方观点与推进逻辑，保留核心论据、数字与责任分工。
       - 所有时间戳必须严格对应原文区间；严禁虚构原文不存在的结论、数字、承诺或待办事项。
    8. 称呼统一与纯净度要求：
       - **称呼统一与正文去编号**：`summary`、`actionItems`（含 `description` 与 `owner`）、`decisions`、`discussionMarkdown` 中统一使用参会角色清单确定的简洁称呼或原文明确提及的责任人姓名，**严禁直接出现原始说话人编号 `S0`/`S1`… 或附加括号编号 `（S0）`、`（S2/S3）`**；同一人在角色清单、摘要、待办与讨论精要中的称呼必须保持一致，不得在待办中擅自改换岗位名称。
       - **禁止暴露内部校对过程**：严禁在总结正文中出现“第N段”、“原ASR为…”、“对照参考词表确认”、“声纹归并/漂移”等内部转写与推理过程描述。
    """
}

public enum AIProviderPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI = "openai"
    case deepSeek = "deepseek"
    case dashScope = "dashscope"
    case volcengine = "volcengine"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .deepSeek: return "DeepSeek"
        case .dashScope: return "通义千问 (DashScope)"
        case .volcengine: return "豆包 / 火山方舟"
        case .custom: return "自定义（OpenAI 兼容）"
        }
    }

    public var fixedBaseURL: String? {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .dashScope: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .volcengine: return "https://ark.cn-beijing.volces.com/api/v3"
        case .custom: return nil
        }
    }

    public var modelPlaceholder: String {
        switch self {
        case .openAI: return "例如 gpt-4o-mini / gpt-4.1"
        case .deepSeek: return "例如 deepseek-chat"
        case .dashScope: return "例如 qwen-plus / qwen-max"
        case .volcengine: return "请输入模型名称或推理接入点 ID"
        case .custom: return "请输入模型名称"
        }
    }

    public static func infer(fromBaseURL rawURL: String) -> AIProviderPreset {
        let normalized = rawURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !normalized.isEmpty else { return .openAI }

        switch normalized {
        case "https://api.openai.com/v1", "https://api.openai.com":
            return .openAI
        case "https://api.deepseek.com/v1", "https://api.deepseek.com":
            return .deepSeek
        case "https://dashscope.aliyuncs.com/compatible-mode/v1", "https://dashscope.aliyuncs.com/compatible-mode":
            return .dashScope
        case "https://ark.cn-beijing.volces.com/api/v3", "https://ark.cn-beijing.volces.com/api":
            return .volcengine
        default:
            return .custom
        }
    }
}

public struct AIProviderProfile: Codable, Sendable, Equatable {
    public var baseURL: String
    public var model: String
    public var isConnectionVerified: Bool

    enum CodingKeys: String, CodingKey {
        case baseURL
        case model
        case isConnectionVerified
    }

    public init(
        baseURL: String = "",
        model: String = "",
        isConnectionVerified: Bool = false
    ) {
        self.baseURL = baseURL
        self.model = model
        self.isConnectionVerified = isConnectionVerified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.isConnectionVerified = try container.decodeIfPresent(Bool.self, forKey: .isConnectionVerified) ?? false
    }
}

public enum AIExecutionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case remoteAPI = "remote_api"
    case localAgent = "local_agent"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .remoteAPI: return "云端模型 API"
        case .localAgent: return "本地 Agent"
        }
    }
}

public enum LocalAgentReasoningEffort: String, Codable, Sendable, CaseIterable, Identifiable {
    case cliDefault = "cli_default"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case xhigh = "xhigh"
    case max = "max"

    public var id: String { rawValue }

    public var cliValue: String? {
        self == .cliDefault ? nil : rawValue
    }

    public var displayName: String {
        switch self {
        case .cliDefault: return "跟随 CLI 默认"
        case .low: return "低（更快）"
        case .medium: return "中（推荐）"
        case .high: return "高（深度推理）"
        case .xhigh: return "极高（XHigh）"
        case .max: return "最大（Max）"
        }
    }

    public static let canonicalOrder: [LocalAgentReasoningEffort] = [.low, .medium, .high, .xhigh, .max]

    public static func recommendedDefault(forSupportedEfforts supported: [LocalAgentReasoningEffort]) -> LocalAgentReasoningEffort {
        if supported.contains(.medium) {
            return .medium
        }
        if supported.contains(.low) {
            return .low
        }
        return supported.first ?? .cliDefault
    }
}

public struct LocalAgentModelOption: Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let displayName: String
    public let supportedEfforts: [LocalAgentReasoningEffort]
    public let defaultEffort: LocalAgentReasoningEffort?
    public let effortVariantIDs: [LocalAgentReasoningEffort: String]

    public init(
        id: String,
        displayName: String,
        supportedEfforts: [LocalAgentReasoningEffort],
        defaultEffort: LocalAgentReasoningEffort? = nil,
        effortVariantIDs: [LocalAgentReasoningEffort: String] = [:]
    ) {
        self.id = id
        self.displayName = displayName
        self.supportedEfforts = supportedEfforts
        self.defaultEffort = defaultEffort
        self.effortVariantIDs = effortVariantIDs
    }
}

public struct LocalAgentModelCatalog: Sendable, Equatable {
    public let provider: LocalAgentProvider
    public let models: [LocalAgentModelOption]
    public let cliDefaultModel: String?
    public let isFallback: Bool

    public init(
        provider: LocalAgentProvider,
        models: [LocalAgentModelOption],
        cliDefaultModel: String? = nil,
        isFallback: Bool = false
    ) {
        self.provider = provider
        self.models = models
        self.cliDefaultModel = cliDefaultModel
        self.isFallback = isFallback
    }
}

public enum LocalAgentProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case antigravity = "antigravity"
    case codex = "codex"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity (agy)"
        case .codex: return "Codex (codex)"
        }
    }

    public var binaryName: String {
        switch self {
        case .antigravity: return "agy"
        case .codex: return "codex"
        }
    }

    public var installCommand: String {
        switch self {
        case .antigravity: return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        case .codex: return "npm i -g @openai/codex@latest"
        }
    }

    public var updateCommand: String {
        switch self {
        case .antigravity: return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        case .codex: return "npm i -g @openai/codex@latest"
        }
    }

    public var loginCommand: String {
        switch self {
        case .antigravity: return "agy"
        case .codex: return "codex login"
        }
    }

    public var minimumRecommendedVersion: String? {
        switch self {
        case .antigravity: return nil
        case .codex: return "0.100.0"
        }
    }

    public var recommendedDefaultModel: String? {
        switch self {
        case .antigravity: return "gemini-helium"
        case .codex: return nil
        }
    }

    public var defaultReasoningEffort: LocalAgentReasoningEffort {
        switch self {
        case .antigravity: return .medium
        case .codex: return .low
        }
    }

    public var fallbackModelOptions: [LocalAgentModelOption] {
        switch self {
        case .antigravity:
            let efforts: [LocalAgentReasoningEffort] = [.low, .medium, .high, .xhigh]
            return [
                LocalAgentModelOption(
                    id: "gemini-helium",
                    displayName: "Gemini Helium",
                    supportedEfforts: efforts,
                    defaultEffort: .medium,
                    effortVariantIDs: [
                        .low: "gemini-helium-low",
                        .medium: "gemini-helium-medium",
                        .high: "gemini-helium-high",
                        .xhigh: "gemini-helium-xhigh",
                    ]
                ),
                LocalAgentModelOption(
                    id: "gemini-4-hydrogen",
                    displayName: "Gemini Hydrogen",
                    supportedEfforts: efforts,
                    defaultEffort: .medium,
                    effortVariantIDs: [
                        .low: "gemini-4-hydrogen-low",
                        .medium: "gemini-4-hydrogen-medium",
                        .high: "gemini-4-hydrogen-high",
                        .xhigh: "gemini-4-hydrogen-xhigh",
                    ]
                ),
                LocalAgentModelOption(
                    id: "gemini-4-neon",
                    displayName: "Gemini Neon",
                    supportedEfforts: efforts,
                    defaultEffort: .medium,
                    effortVariantIDs: [
                        .low: "gemini-4-neon-low",
                        .medium: "gemini-4-neon-medium",
                        .high: "gemini-4-neon-high",
                        .xhigh: "gemini-4-neon-xhigh",
                    ]
                ),
            ]
        case .codex:
            return []
        }
    }

    public var defaultBinaryExamplePath: String {
        switch self {
        case .antigravity: return "例如 /Users/name/.local/bin/agy"
        case .codex: return "例如 /opt/homebrew/bin/codex"
        }
    }

    public var supportsMCPToggle: Bool {
        switch self {
        case .antigravity: return true
        case .codex: return false
        }
    }
}

public struct LocalAgentConfig: Codable, Sendable, Equatable {
    public var provider: LocalAgentProvider
    public var customBinaryPath: String
    public var model: String
    public var followCLIDefaultModel: Bool
    public var reasoningEffort: LocalAgentReasoningEffort
    public var allowArchiveReadAccess: Bool
    public var allowMCPTools: Bool
    public var timeoutSeconds: Int
    public var isConnectionVerified: Bool

    public var effectiveModel: String? {
        if followCLIDefaultModel {
            return nil
        }
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return provider.recommendedDefaultModel
    }

    enum CodingKeys: String, CodingKey {
        case provider
        case customBinaryPath
        case model
        case followCLIDefaultModel
        case reasoningEffort
        case allowArchiveReadAccess
        case allowMCPTools
        case timeoutSeconds
        case isConnectionVerified
    }

    public init(
        provider: LocalAgentProvider = .antigravity,
        customBinaryPath: String = "",
        model: String = "",
        followCLIDefaultModel: Bool = false,
        reasoningEffort: LocalAgentReasoningEffort? = nil,
        allowArchiveReadAccess: Bool = true,
        allowMCPTools: Bool = false,
        timeoutSeconds: Int = 600,
        isConnectionVerified: Bool = false
    ) {
        self.provider = provider
        self.customBinaryPath = customBinaryPath
        self.model = model
        self.followCLIDefaultModel = followCLIDefaultModel
        self.reasoningEffort = reasoningEffort ?? provider.defaultReasoningEffort
        self.allowArchiveReadAccess = allowArchiveReadAccess
        self.allowMCPTools = allowMCPTools
        self.timeoutSeconds = timeoutSeconds
        self.isConnectionVerified = isConnectionVerified
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let provider = try container.decodeIfPresent(LocalAgentProvider.self, forKey: .provider) ?? .antigravity
        let defaults = LocalAgentConfig(provider: provider)
        self.provider = provider
        self.customBinaryPath = try container.decodeIfPresent(String.self, forKey: .customBinaryPath) ?? defaults.customBinaryPath
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        self.followCLIDefaultModel = try container.decodeIfPresent(Bool.self, forKey: .followCLIDefaultModel) ?? defaults.followCLIDefaultModel
        self.reasoningEffort = try container.decodeIfPresent(LocalAgentReasoningEffort.self, forKey: .reasoningEffort) ?? provider.defaultReasoningEffort
        self.allowArchiveReadAccess = try container.decodeIfPresent(Bool.self, forKey: .allowArchiveReadAccess) ?? defaults.allowArchiveReadAccess
        self.allowMCPTools = try container.decodeIfPresent(Bool.self, forKey: .allowMCPTools) ?? defaults.allowMCPTools
        self.timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? defaults.timeoutSeconds
        self.isConnectionVerified = try container.decodeIfPresent(Bool.self, forKey: .isConnectionVerified) ?? defaults.isConnectionVerified
    }
}

public struct AIConfig: Codable, Sendable, Equatable {
    public var executionMode: AIExecutionMode
    public var localAgent: LocalAgentConfig
    public var provider: AIProviderPreset
    public var baseURL: String
    public var model: String
    public var chunkCharacterLimit: Int
    public var customDialoguePrompt: String?
    public var customSummaryPrompt: String?
    public var domainGlossary: [String]
    public var allowArchiveReadAccess: Bool
    public var providerProfiles: [String: AIProviderProfile]

    enum CodingKeys: String, CodingKey {
        case executionMode
        case localAgent
        case provider
        case baseURL
        case model
        case chunkCharacterLimit
        case customDialoguePrompt
        case customSummaryPrompt
        case domainGlossary
        case allowArchiveReadAccess
        case providerProfiles
    }

    public init(
        executionMode: AIExecutionMode = .remoteAPI,
        localAgent: LocalAgentConfig = LocalAgentConfig(),
        provider: AIProviderPreset = .openAI,
        baseURL: String? = nil,
        model: String = "",
        chunkCharacterLimit: Int = 15_000,
        customDialoguePrompt: String? = nil,
        customSummaryPrompt: String? = nil,
        domainGlossary: [String] = [],
        allowArchiveReadAccess: Bool = true,
        providerProfiles: [String: AIProviderProfile] = [:]
    ) {
        self.executionMode = executionMode
        self.localAgent = localAgent
        self.provider = provider
        self.baseURL = baseURL ?? provider.fixedBaseURL ?? ""
        self.model = model
        self.chunkCharacterLimit = chunkCharacterLimit
        self.customDialoguePrompt = customDialoguePrompt
        self.customSummaryPrompt = customSummaryPrompt
        self.domainGlossary = Self.normalizeGlossaryEntries(domainGlossary)
        self.allowArchiveReadAccess = allowArchiveReadAccess
        self.providerProfiles = providerProfiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AIConfig()
        self.executionMode = try container.decodeIfPresent(AIExecutionMode.self, forKey: .executionMode) ?? defaults.executionMode
        self.localAgent = try container.decodeIfPresent(LocalAgentConfig.self, forKey: .localAgent) ?? defaults.localAgent
        let decodedBaseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? defaults.baseURL
        self.baseURL = decodedBaseURL
        if container.contains(.provider) {
            self.provider = try container.decodeIfPresent(AIProviderPreset.self, forKey: .provider)
                ?? AIProviderPreset.infer(fromBaseURL: decodedBaseURL)
        } else {
            self.provider = AIProviderPreset.infer(fromBaseURL: decodedBaseURL)
        }
        self.model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.chunkCharacterLimit = try container.decodeIfPresent(Int.self, forKey: .chunkCharacterLimit) ?? defaults.chunkCharacterLimit
        self.customDialoguePrompt = try container.decodeIfPresent(String.self, forKey: .customDialoguePrompt)
        self.customSummaryPrompt = try container.decodeIfPresent(String.self, forKey: .customSummaryPrompt)
        self.domainGlossary = Self.normalizeGlossaryEntries(
            try container.decodeIfPresent([String].self, forKey: .domainGlossary) ?? defaults.domainGlossary
        )
        self.allowArchiveReadAccess = try container.decodeIfPresent(Bool.self, forKey: .allowArchiveReadAccess)
            ?? self.localAgent.allowArchiveReadAccess
        var profiles = try container.decodeIfPresent([String: AIProviderProfile].self, forKey: .providerProfiles) ?? [:]
        if !container.contains(.providerProfiles) {
            let trimmedModel = self.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedURL = self.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedModel.isEmpty || (self.provider == .custom && !trimmedURL.isEmpty) {
                profiles[self.provider.rawValue] = AIProviderProfile(
                    baseURL: self.provider.fixedBaseURL ?? self.baseURL,
                    model: self.model,
                    isConnectionVerified: true
                )
            }
        }
        self.providerProfiles = profiles
    }

    public func profile(for provider: AIProviderPreset) -> AIProviderProfile {
        if let stored = providerProfiles[provider.rawValue] {
            return AIProviderProfile(
                baseURL: provider.fixedBaseURL ?? stored.baseURL,
                model: stored.model,
                isConnectionVerified: stored.isConnectionVerified
            )
        }
        return AIProviderProfile(
            baseURL: provider.fixedBaseURL ?? "",
            model: "",
            isConnectionVerified: false
        )
    }

    public mutating func syncCurrentProviderProfile(isVerified: Bool? = nil) {
        let existing = providerProfiles[provider.rawValue]
        providerProfiles[provider.rawValue] = AIProviderProfile(
            baseURL: provider.fixedBaseURL ?? baseURL,
            model: model,
            isConnectionVerified: isVerified ?? existing?.isConnectionVerified ?? false
        )
    }

    public mutating func switchProvider(
        to newProvider: AIProviderPreset,
        currentProviderVerified: Bool? = nil
    ) {
        guard newProvider != provider else { return }
        syncCurrentProviderProfile(isVerified: currentProviderVerified)
        provider = newProvider
        let next = profile(for: newProvider)
        baseURL = newProvider.fixedBaseURL ?? next.baseURL
        model = next.model
    }

    public static func parseDomainGlossary(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: "\n\r,，、;；")
        return normalizeGlossaryEntries(raw.components(separatedBy: separators))
    }

    private static func normalizeGlossaryEntries(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    public var formattedDomainGlossary: String {
        domainGlossary.joined(separator: "、")
    }

    public var isUsingCustomDialoguePrompt: Bool {
        guard let trimmed = customDialoguePrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return trimmed != DefaultAIPrompts.dialogueOrganizationInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isUsingCustomSummaryPrompt: Bool {
        guard let trimmed = customSummaryPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return trimmed != DefaultAIPrompts.summarySynthesisInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var effectiveDialoguePrompt: String {
        if let trimmed = customDialoguePrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            return trimmed
        }
        return DefaultAIPrompts.dialogueOrganizationInstructions
    }

    public var effectiveSummaryPrompt: String {
        if let trimmed = customSummaryPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty {
            return trimmed
        }
        return DefaultAIPrompts.summarySynthesisInstructions
    }
}

public struct FeishuConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var appID: String
    public var rootFolderToken: String
    public var receiveID: String
    public var receiveIDType: FeishuReceiveIDType

    enum CodingKeys: String, CodingKey {
        case enabled
        case appID
        case rootFolderToken
        case receiveID
        case receiveIDType
    }

    public init(
        enabled: Bool = false,
        appID: String = "",
        rootFolderToken: String = "",
        receiveID: String = "",
        receiveIDType: FeishuReceiveIDType = .openID
    ) {
        self.enabled = enabled
        self.appID = appID
        self.rootFolderToken = rootFolderToken
        self.receiveID = receiveID
        self.receiveIDType = receiveIDType
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FeishuConfig()
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        self.appID = try container.decodeIfPresent(String.self, forKey: .appID) ?? defaults.appID
        self.rootFolderToken = try container.decodeIfPresent(String.self, forKey: .rootFolderToken) ?? defaults.rootFolderToken
        self.receiveID = try container.decodeIfPresent(String.self, forKey: .receiveID) ?? defaults.receiveID
        self.receiveIDType = try container.decodeIfPresent(FeishuReceiveIDType.self, forKey: .receiveIDType) ?? defaults.receiveIDType
    }
}

public struct ClerkConfig: Codable, Sendable, Equatable {
    public var ai: AIConfig
    public var feishu: FeishuConfig
    public var localDirectoryPush: LocalDirectoryPushConfig
    public var activePushProvider: PushProvider?
    public var localArchiveDirectory: String
    public var powerMode: PowerMode
    public var workerMemoryMode: WorkerMemoryMode
    public var asrProvider: String
    public var asrModel: String
    public var asrLanguage: String
    public var enableForcedAligner: Bool
    public var diarizationEnabled: Bool
    public var diarizationProvider: String
    public var shortRecordingDiarizationThresholdSeconds: Double
    public var localOnlyMode: Bool
    public var workerSocketPath: String
    public var externalWorkerSocketPath: String?
    public var reprocessOnHashChange: Bool
    public var launchAtLogin: Bool
    public var modelMirror: ModelMirrorPreset
    public var customModelMirrorURL: String
    public var debugModeEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case ai
        case feishu
        case localDirectoryPush
        case activePushProvider
        case localArchiveDirectory
        case powerMode
        case workerMemoryMode
        case asrProvider
        case asrModel
        case asrLanguage
        case enableForcedAligner
        case diarizationEnabled
        case diarizationProvider
        case shortRecordingDiarizationThresholdSeconds
        case localOnlyMode
        case workerSocketPath
        case externalWorkerSocketPath
        case reprocessOnHashChange
        case launchAtLogin
        case modelMirror
        case customModelMirrorURL
        case debugModeEnabled
    }

    public init(
        ai: AIConfig = AIConfig(),
        feishu: FeishuConfig = FeishuConfig(),
        localDirectoryPush: LocalDirectoryPushConfig = LocalDirectoryPushConfig(),
        activePushProvider: PushProvider? = nil,
        localArchiveDirectory: String = ClerkPaths.defaultArchiveDirectory.path,
        powerMode: PowerMode = .powerSavingWakeRescan,
        workerMemoryMode: WorkerMemoryMode = .lazyIdleExit(timeoutSeconds: 600),
        asrProvider: String = "mlx-qwen3-asr",
        asrModel: String = "qwen3-asr-1.7b-8bit",
        asrLanguage: String = "auto",
        enableForcedAligner: Bool = true,
        diarizationEnabled: Bool = true,
        diarizationProvider: String = "speech-swift-argmax",
        shortRecordingDiarizationThresholdSeconds: Double = 15.0,
        localOnlyMode: Bool = false,
        workerSocketPath: String = ClerkPaths.defaultWorkerSocketURL.path,
        externalWorkerSocketPath: String? = nil,
        reprocessOnHashChange: Bool = false,
        launchAtLogin: Bool = false,
        modelMirror: ModelMirrorPreset = .modelScope,
        customModelMirrorURL: String = "",
        debugModeEnabled: Bool = false
    ) {
        self.ai = ai
        var normalizedFeishu = feishu
        var normalizedLocalDir = localDirectoryPush
        if let activePushProvider {
            switch activePushProvider {
            case .feishu:
                normalizedFeishu.enabled = true
            case .localDirectory:
                normalizedLocalDir.enabled = true
            }
        }
        self.feishu = normalizedFeishu
        self.localDirectoryPush = normalizedLocalDir
        self.activePushProvider = PushProvider.allCases.first { provider in
            switch provider {
            case .feishu: return normalizedFeishu.enabled
            case .localDirectory: return normalizedLocalDir.enabled
            }
        }
        self.localArchiveDirectory = localArchiveDirectory
        self.powerMode = powerMode
        self.workerMemoryMode = workerMemoryMode
        self.asrProvider = asrProvider
        self.asrModel = asrModel
        self.asrLanguage = asrLanguage
        self.enableForcedAligner = enableForcedAligner
        self.diarizationEnabled = diarizationEnabled
        self.diarizationProvider = Self.normalizedDiarizationProvider(diarizationProvider)
        self.shortRecordingDiarizationThresholdSeconds = shortRecordingDiarizationThresholdSeconds
        self.localOnlyMode = localOnlyMode
        self.workerSocketPath = workerSocketPath
        self.externalWorkerSocketPath = externalWorkerSocketPath
        self.reprocessOnHashChange = reprocessOnHashChange
        self.launchAtLogin = launchAtLogin
        self.modelMirror = modelMirror
        self.customModelMirrorURL = customModelMirrorURL
        self.debugModeEnabled = debugModeEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ClerkConfig()
        self.ai = try container.decodeIfPresent(AIConfig.self, forKey: .ai) ?? defaults.ai
        var decodedFeishu = try container.decodeIfPresent(FeishuConfig.self, forKey: .feishu) ?? defaults.feishu
        var decodedLocalDir = try container.decodeIfPresent(LocalDirectoryPushConfig.self, forKey: .localDirectoryPush) ?? defaults.localDirectoryPush
        let hasLocalDirectoryConfig = container.contains(.localDirectoryPush)

        if hasLocalDirectoryConfig {
            // Modern multi-channel format: trust each channel's own `enabled` flag independently.
        } else if container.contains(.activePushProvider) {
            // Legacy v1.0.5 single-provider format migration.
            let decodedProvider = try container.decodeIfPresent(PushProvider.self, forKey: .activePushProvider)
            decodedFeishu.enabled = (decodedProvider == .feishu)
            decodedLocalDir.enabled = false
        }
        self.feishu = decodedFeishu
        self.localDirectoryPush = decodedLocalDir
        self.activePushProvider = PushProvider.allCases.first { provider in
            switch provider {
            case .feishu: return decodedFeishu.enabled
            case .localDirectory: return decodedLocalDir.enabled
            }
        }
        self.localArchiveDirectory = try container.decodeIfPresent(String.self, forKey: .localArchiveDirectory) ?? defaults.localArchiveDirectory
        self.powerMode = try container.decodeIfPresent(PowerMode.self, forKey: .powerMode) ?? defaults.powerMode
        self.workerMemoryMode = try container.decodeIfPresent(WorkerMemoryMode.self, forKey: .workerMemoryMode) ?? defaults.workerMemoryMode
        self.asrProvider = try container.decodeIfPresent(String.self, forKey: .asrProvider) ?? defaults.asrProvider
        self.asrModel = try container.decodeIfPresent(String.self, forKey: .asrModel) ?? defaults.asrModel
        self.asrLanguage = try container.decodeIfPresent(String.self, forKey: .asrLanguage) ?? defaults.asrLanguage
        self.enableForcedAligner = try container.decodeIfPresent(Bool.self, forKey: .enableForcedAligner) ?? defaults.enableForcedAligner
        self.diarizationEnabled = try container.decodeIfPresent(Bool.self, forKey: .diarizationEnabled) ?? defaults.diarizationEnabled
        self.diarizationProvider = Self.normalizedDiarizationProvider(
            try container.decodeIfPresent(String.self, forKey: .diarizationProvider) ?? defaults.diarizationProvider
        )
        self.shortRecordingDiarizationThresholdSeconds = try container.decodeIfPresent(Double.self, forKey: .shortRecordingDiarizationThresholdSeconds) ?? defaults.shortRecordingDiarizationThresholdSeconds
        self.localOnlyMode = try container.decodeIfPresent(Bool.self, forKey: .localOnlyMode) ?? defaults.localOnlyMode
        self.workerSocketPath = try container.decodeIfPresent(String.self, forKey: .workerSocketPath) ?? defaults.workerSocketPath
        self.externalWorkerSocketPath = try container.decodeIfPresent(String.self, forKey: .externalWorkerSocketPath)
        self.reprocessOnHashChange = try container.decodeIfPresent(Bool.self, forKey: .reprocessOnHashChange) ?? defaults.reprocessOnHashChange
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.modelMirror = try container.decodeIfPresent(ModelMirrorPreset.self, forKey: .modelMirror) ?? defaults.modelMirror
        self.customModelMirrorURL = try container.decodeIfPresent(String.self, forKey: .customModelMirrorURL) ?? defaults.customModelMirrorURL
        self.debugModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .debugModeEnabled) ?? defaults.debugModeEnabled
    }

    public static let defaultDiarizationProvider = "speech-swift-argmax"

    public static func normalizedDiarizationProvider(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "fluidaudio" {
            return defaultDiarizationProvider
        }
        return trimmed
    }

    public var enabledPushProviders: [PushProvider] {
        PushProvider.allCases.filter { isPushProviderEnabled($0) }
    }

    public func isPushProviderEnabled(_ provider: PushProvider) -> Bool {
        switch provider {
        case .feishu:
            return feishu.enabled
        case .localDirectory:
            return localDirectoryPush.enabled
        }
    }

    public mutating func setPushProvider(_ provider: PushProvider, enabled: Bool) {
        switch provider {
        case .feishu:
            feishu.enabled = enabled
        case .localDirectory:
            localDirectoryPush.enabled = enabled
        }
        activePushProvider = enabledPushProviders.first
    }

    public var effectiveWorkerSocketPath: String {
        if let external = externalWorkerSocketPath, !external.isEmpty {
            return external
        }
        return workerSocketPath
    }

    public var effectiveModelMirrorBaseURL: String {
        resolvedModelMirrorBaseURL()
    }

    public var effectiveModelMirrorFallbackChain: [String] {
        resolvedModelMirrorFallbackChain()
    }

    public func resolvedModelMirrorBaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        let envEndpoint = environment["HF_ENDPOINT"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        switch modelMirror {
        case .modelScope:
            return "https://www.modelscope.cn"
        case .huggingFace:
            return "https://huggingface.co"
        case .hfMirror:
            if let envEndpoint, !envEndpoint.isEmpty {
                return envEndpoint
            }
            return "https://hf-mirror.com"
        case .custom:
            let custom = customModelMirrorURL
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !custom.isEmpty {
                return custom
            }
            if let envEndpoint, !envEndpoint.isEmpty {
                return envEndpoint
            }
            return "https://www.modelscope.cn"
        }
    }

    public func resolvedModelMirrorFallbackChain(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let primary = resolvedModelMirrorBaseURL(environment: environment)
        let fallbacks: [String]
        switch modelMirror {
        case .modelScope:
            fallbacks = ["https://hf-mirror.com", "https://huggingface.co"]
        case .hfMirror:
            fallbacks = ["https://www.modelscope.cn", "https://huggingface.co"]
        case .huggingFace:
            fallbacks = ["https://www.modelscope.cn", "https://hf-mirror.com"]
        case .custom:
            fallbacks = ["https://www.modelscope.cn", "https://hf-mirror.com", "https://huggingface.co"]
        }

        var result: [String] = []
        var seen: Set<String> = []
        for candidate in [primary] + fallbacks {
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
}

public enum ClerkPaths {
    public static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Clerk", isDirectory: true)
    }

    public static var defaultConfigURL: URL {
        applicationSupportDirectory.appendingPathComponent("config.json")
    }

    public static var defaultDatabaseURL: URL {
        applicationSupportDirectory.appendingPathComponent("clerk.db")
    }

    public static var defaultStagingDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("staging", isDirectory: true)
    }

    public static var defaultArtifactsDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("artifacts", isDirectory: true)
    }

    public static var defaultRunDirectory: URL {
        applicationSupportDirectory.appendingPathComponent("run", isDirectory: true)
    }

    public static var defaultWorkerSocketURL: URL {
        defaultRunDirectory.appendingPathComponent("worker.sock")
    }

    public static var defaultSecretsURL: URL {
        applicationSupportDirectory.appendingPathComponent("secrets.enc")
    }

    public static var defaultArchiveDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return docs.appendingPathComponent("Clerk", isDirectory: true)
    }
}

public actor ClerkConfigStore {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL = ClerkPaths.defaultConfigURL) {
        self.fileURL = fileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = encoder
        self.decoder = JSONDecoder()
    }

    public func load() throws -> ClerkConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ClerkConfig()
        }
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode(ClerkConfig.self, from: data)
    }

    public func save(_ config: ClerkConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}
