import AppKit
import ClerkCore
import ClerkWorkerKit
import SwiftUI

// MARK: - 1. 通用

struct GeneralSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case archiveDirectory
    }

    var body: some View {
        Form {
            Section("启动与电源") {
                Toggle("登录时自动启动 Clerk", isOn: $viewModel.config.launchAtLogin)
                    .onChange(of: viewModel.config.launchAtLogin) { _, _ in
                        viewModel.autoSaveNow()
                    }

                Picker(selection: $viewModel.config.powerMode) {
                    Text("省电唤醒补扫模式（推荐 MacBook）")
                        .tag(PowerMode.powerSavingWakeRescan)
                    Text("实时自动化模式（推荐插电 Mac mini）")
                        .tag(PowerMode.realtimeAlwaysOn)
                } label: {
                    ClerkLabelWithTip(
                        title: "防休眠策略",
                        summary: "控制录音处理期间是否阻止 Mac 自动休眠。",
                        detail: "• 省电唤醒补扫（推荐 MacBook）：仅在处理队列活跃时防休眠，唤醒后自动补扫新录音。\n• 实时自动化（推荐插电 Mac mini）：运行期间持续防深度休眠（允许熄屏），iCloud 同步后秒级触发。"
                    )
                }
                .onChange(of: viewModel.config.powerMode) { _, _ in
                    viewModel.autoSaveNow()
                }
            }

            Section("本地归档") {
                HStack {
                    TextField("本地归档目录", text: $viewModel.config.localArchiveDirectory)
                        .focused($focusedField, equals: .archiveDirectory)
                        .onSubmit {
                            viewModel.autoSaveNow()
                        }
                    Button("选择…") {
                        chooseArchiveDirectory()
                    }
                    .buttonStyle(.clerkSecondary)
                    Button("打开") {
                        viewModel.openArchiveDirectory()
                    }
                    .buttonStyle(.clerkSecondary)
                }

                Text("存放每条录音生成的完整工作目录，包括会议纪要、对话实录、原始音频副本与调试日志（默认 ~/Documents/Clerk）。应用配置、数据库与本地模型仍保存在系统 Application Support 目录；修改后仅对后续新处理或重新处理的录音生效，不会自动移动已有文件。若只需将纯净的会议纪要（标准 Markdown）导出到外部笔记库，请前往「推送配置」开启「本地目录」。")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("调试模式（Debug）") {
                Toggle(isOn: $viewModel.config.debugModeEnabled) {
                    ClerkLabelWithTip(
                        title: "开启 Debug 调试文档输出",
                        summary: "开启后会在每条录音的工作目录内生成 debug 子目录，保存各阶段纯文本调试日志。",
                        detail: "包含 ASR、双引擎说话人分离、对齐、压缩输入、AI 往返与最终产物日志，便于排查效果问题。"
                    )
                }
                .onChange(of: viewModel.config.debugModeEnabled) { _, _ in
                    viewModel.autoSaveNow()
                }
            }

            Section("诊断日志") {
                if let report = viewModel.lastScanReport {
                    HStack {
                        Text("最近扫描语音备忘录")
                            .font(.subheadline)
                        Spacer()
                        Text(RecordingDisplay.formatDate(report.scannedAt))
                            .font(ClerkDesign.Typography.helperText)
                            .foregroundStyle(.secondary)
                    }
                    Text("本地音频 \(report.activeDiscoveredCount) 条 · 数据库记录 \(report.activeDatabaseRecords)/\(report.totalDatabaseRecords) 条 · 待下载 \(report.cloudPending.count) 条 · 跳过 \(report.skippedEntries.count) 项")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.secondary)
                } else {
                    Text("尚无本次运行的扫描统计，点击「我的录音」右上角刷新即可生成。")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("导出的诊断报告会自动脱敏 API Key、App Secret 与会议原文。")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看扫描日志") {
                        viewModel.openVoiceMemosScanLog()
                    }
                    .buttonStyle(.clerkSecondary)
                    Button("导出脱敏诊断日志…") {
                        Task { await viewModel.exportRedactedDiagnostics() }
                    }
                    .buttonStyle(.clerkSecondary)
                }
            }

            Section {
                ClerkDisclosureHeader(title: "高级选项", isExpanded: $showAdvanced)
                if showAdvanced {
                    Toggle(isOn: $viewModel.config.reprocessOnHashChange) {
                        ClerkLabelWithTip(
                            title: "文件哈希变更时重新处理（二次裁剪兼容）",
                            summary: "如果你后续在语音备忘录中裁剪或重新编辑了同一条录音，Clerk 会检测到音频内容变化并重新处理。",
                            detail: "未开启时，同一条已处理录音不会因为源文件变化而自动重跑。"
                        )
                    }
                    .onChange(of: viewModel.config.reprocessOnHashChange) { _, _ in
                        viewModel.autoSaveNow()
                    }
                }
            }

            Section("关于 Clerk") {
                HStack(spacing: 14) {
                    AppIconProvider.swiftUIImage
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.8"
                        Text("Clerk")
                            .font(.headline)
                        Text("v\(appVersion) · Pure Swift · Native macOS 14+")
                            .font(ClerkDesign.Typography.helperText)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("未签名分发提示：若首次打开提示“已损坏或无法验证开发者”，请在终端执行：xattr -cr /Applications/Clerk.app")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Section("第三方开源依赖与模型许可") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("• mlx-audio-swift — MIT License")
                    Text("• speech-swift — Apache 2.0 License；Community-1 模型 — CC BY 4.0")
                    Text("• Argmax SpeakerKit — MIT License；SpeakerKit CoreML 模型 — CC BY 4.0")
                    Text("• Qwen3-ASR / Qwen3-ForcedAligner — Apache 2.0 License")
                }
                .font(ClerkDesign.Typography.helperText)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && oldValue != newValue {
                viewModel.autoSaveNow()
            }
        }
        .onDisappear {
            Task { await viewModel.flushAutoSave() }
        }
    }

    private func chooseArchiveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.config.localArchiveDirectory = url.path
            viewModel.autoSaveNow()
        }
    }
}

// MARK: - Shared Controls

struct RevealableSecretField: View {
    @Binding var text: String
    var prompt: String
    var roundedBorder: Bool = false
    var onCommit: () -> Void = {}
    @State private var isRevealed = false
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            if roundedBorder {
                fieldContent
                    .textFieldStyle(.roundedBorder)
            } else {
                fieldContent
            }

            Button {
                isRevealed.toggle()
            } label: {
                Image(systemName: isRevealed ? "eye.slash" : "eye")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.clerkSubtleIcon)
            .help(isRevealed ? "隐藏 API Key" : "显示 API Key")
            .accessibilityLabel(isRevealed ? "隐藏 API Key" : "显示 API Key")
        }
        .onChange(of: isFieldFocused) { oldValue, newValue in
            if oldValue && !newValue {
                onCommit()
            }
        }
    }

    @ViewBuilder
    private var fieldContent: some View {
        if isRevealed {
            TextField("", text: $text, prompt: Text(prompt))
                .focused($isFieldFocused)
                .onSubmit {
                    onCommit()
                }
        } else {
            SecureField("", text: $text, prompt: Text(prompt))
                .focused($isFieldFocused)
                .onSubmit {
                    onCommit()
                }
        }
    }
}

// MARK: - 2. 本地模型

struct ModelsAudioSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case threshold
        case externalSocket
    }

    private static let knownASRModels: [(id: String, title: String)] = [
        ("qwen3-asr-1.7b-8bit", "Qwen3-ASR 1.7B (8-bit，推荐)"),
    ]

    var body: some View {
        Form {
            Section("本地模型与镜像加速") {
                ModelMirrorPickerView(viewModel: viewModel)
                DetectedLocalCachesBannerView(viewModel: viewModel)

                BuiltInDiarizerStatusRow(viewModel: viewModel)

                ForEach(ModelManager.userManagedSpecs, id: \.id) { spec in
                    ModelRowView(viewModel: viewModel, spec: spec)
                }

                HStack {
                    Button("下载缺失模型") {
                        Task { await viewModel.downloadAllMissingModels() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .disabled(viewModel.areUserManagedModelsReady || viewModel.isDownloadingModels)

                    Button("刷新状态") {
                        Task { await viewModel.refreshModelStatus() }
                    }
                    .buttonStyle(.clerkSecondary)
                }
            }

            Section("转写与说话人分离") {
                Picker("语音识别模型", selection: $viewModel.config.asrModel) {
                    ForEach(Self.knownASRModels, id: \.id) { item in
                        Text(item.title).tag(item.id)
                    }
                    if !Self.knownASRModels.contains(where: { $0.id == viewModel.config.asrModel }) {
                        Text(viewModel.config.asrModel).tag(viewModel.config.asrModel)
                    }
                }
                .onChange(of: viewModel.config.asrModel) { _, _ in
                    viewModel.autoSaveNow()
                }

                Picker("识别语言", selection: $viewModel.config.asrLanguage) {
                    Text("自动识别").tag("auto")
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                .onChange(of: viewModel.config.asrLanguage) { _, _ in
                    viewModel.autoSaveNow()
                }

                Toggle("启用说话人分离 (speech-swift + Argmax)", isOn: $viewModel.config.diarizationEnabled)
                    .onChange(of: viewModel.config.diarizationEnabled) { _, _ in
                        viewModel.autoSaveNow()
                    }

                Toggle(isOn: $viewModel.config.enableForcedAligner) {
                    ClerkLabelWithTip(
                        title: "启用字词级时间戳对齐",
                        summary: "为每个识别出的字词补充精确时间戳，显著提升说话人与字幕分段的匹配准确度。",
                        detail: "依赖本地强制对齐模型，处理耗时略微增加，建议保持开启。"
                    )
                }
                .onChange(of: viewModel.config.enableForcedAligner) { _, _ in
                    viewModel.autoSaveNow()
                }
            }

            Section {
                ClerkDisclosureHeader(title: "高级选项", isExpanded: $showAdvanced)
                if showAdvanced {
                    HStack {
                        Text("短录音跳过分离阈值（秒）")
                        Spacer()
                        TextField(
                            "秒",
                            value: $viewModel.config.shortRecordingDiarizationThresholdSeconds,
                            format: .number
                        )
                        .frame(width: 70)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .threshold)
                        .onSubmit {
                            viewModel.autoSaveNow()
                        }
                    }

                    Picker(selection: workerResidentBinding) {
                        Text("懒加载 + 空闲超时自动退出（释放内存）").tag(false)
                        Text("常驻内存不卸载").tag(true)
                    } label: {
                        ClerkLabelWithTip(
                            title: "Worker 内存管理模式",
                            summary: "控制本地语音识别进程在空闲时是否释放模型占用的内存。",
                            detail: "• 懒加载 + 空闲退出：10 分钟无任务自动释放内存，适合日常轻度使用。\n• 常驻内存：连续处理多条录音无需重新加载模型，但会持续占用数 GB 内存。"
                        )
                    }

                    TextField(
                        "外部 Worker Socket 路径（可选，留空使用内置）",
                        text: externalSocketBinding
                    )
                    .focused($focusedField, equals: .externalSocket)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && oldValue != newValue {
                viewModel.autoSaveNow()
            }
        }
        .onDisappear {
            Task { await viewModel.flushAutoSave() }
        }
    }

    private var workerResidentBinding: Binding<Bool> {
        Binding(
            get: {
                if case .alwaysResident = viewModel.config.workerMemoryMode {
                    return true
                }
                return false
            },
            set: { isResident in
                viewModel.config.workerMemoryMode = isResident
                    ? .alwaysResident
                    : .lazyIdleExit(timeoutSeconds: 600)
                viewModel.autoSaveNow()
            }
        )
    }

    private var externalSocketBinding: Binding<String> {
        Binding(
            get: { viewModel.config.externalWorkerSocketPath ?? "" },
            set: {
                viewModel.config.externalWorkerSocketPath = $0.isEmpty ? nil : $0
            }
        )
    }
}

// MARK: - 3. AI 纪要

struct RemoteAISettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false
    @State private var glossaryDraft = ""
    @State private var hasLoadedGlossary = false
    @State private var showCustomAgentModelField = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case baseURL
        case model
        case glossary
        case summaryPrompt
        case chunkLimit
        case agentBinaryPath
        case agentModel
        case agentTimeout
    }

    private var executionModeBinding: Binding<AIExecutionMode> {
        Binding(
            get: { viewModel.config.ai.executionMode },
            set: { viewModel.selectAIExecutionMode($0) }
        )
    }

    private var aiProviderBinding: Binding<AIProviderPreset> {
        Binding(
            get: { viewModel.config.ai.provider },
            set: { viewModel.selectAIProvider($0) }
        )
    }

    private var aiSummaryEnabledBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isAISummaryEnabled },
            set: { isEnabled in
                guard viewModel.isAIConnectionVerified else { return }
                viewModel.config.localOnlyMode = !isEnabled
                viewModel.autoSaveNow()
            }
        )
    }

    var body: some View {
        Form {
            aiModeAndConfigSection
            glossarySection
            summaryPromptSection
            advancedAISection
        }
        .formStyle(.grouped)
        .onAppear {
            glossaryDraft = viewModel.config.ai.formattedDomainGlossary
            hasLoadedGlossary = true
        }
        .task {
            guard viewModel.config.ai.executionMode == .localAgent else { return }
            let needsCatalog = viewModel.localAgentModelCatalog?.provider != viewModel.config.ai.localAgent.provider
            if (viewModel.localAgentDetectedPath == nil || viewModel.localAgentDetectedVersion == nil)
                && !viewModel.isDetectingLocalAgent {
                await viewModel.refreshLocalAgentDetection()
            } else if viewModel.localAgentDetectedPath != nil
                && needsCatalog
                && !viewModel.isLoadingLocalAgentModels {
                await viewModel.refreshLocalAgentModels()
            }
        }
        .onChange(of: viewModel.config.ai.domainGlossary) { _, newValue in
            if AIConfig.parseDomainGlossary(glossaryDraft) != newValue {
                glossaryDraft = viewModel.config.ai.formattedDomainGlossary
            }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && oldValue != newValue {
                viewModel.autoSaveNow()
                if oldValue == .agentBinaryPath {
                    Task { await viewModel.refreshLocalAgentDetection() }
                }
            }
        }
        .onDisappear {
            Task { await viewModel.flushAutoSave() }
        }
    }

    private var aiModeAndConfigSection: some View {
        Section("AI 纪要方式与配置") {
            HStack {
                ClerkLabelWithTip(
                    title: "AI 纪要方式",
                    summary: "选择由云端模型 API 还是本机已安装的本地 Agent 生成会议纪要。",
                    detail: "• 云端模型 API：直连模型接口，速度快、按量计费。\n• 本地 Agent：复用本机已登录的 Agent 工具，无需单独配置 API Key。"
                )
                Spacer()
                ClerkSegmentedControl(
                    selection: executionModeBinding,
                    options: AIExecutionMode.allCases,
                    title: \.displayName
                )
            }

            if viewModel.config.ai.executionMode == .remoteAPI {
                remoteAPIConfigControls
            } else {
                localAgentConfigControls
            }

            Toggle(isOn: aiSummaryEnabledBinding) {
                if viewModel.config.ai.executionMode == .localAgent {
                    ClerkLabelWithTip(
                        title: "启用 AI 纪要",
                        summary: "转写完成后调用本机 Agent 进行纠错、说话人归并并生成结构化会议纪要。",
                        detail: "关闭后仅在本地完成转写并保存对话原文，不会调用本地 Agent。",
                        caution: "每次总结会消耗对应 Agent 账号的订阅额度。"
                    )
                } else {
                    ClerkLabelWithTip(
                        title: "启用 AI 纪要",
                        summary: "转写完成后调用当前 AI 模型进行纠错、说话人归并并生成结构化会议纪要。",
                        detail: "关闭后仅在本地完成转写并保存对话原文，不会向远端发送任何文本。"
                    )
                }
            }
            .disabled(!viewModel.isAIConnectionVerified)

            if !viewModel.isAIConnectionVerified {
                let bannerMessage = viewModel.config.ai.executionMode == .localAgent
                    ? "请确认本地 Agent 已安装并点击「测试连接」，验证通过后即可开启 AI 纪要。"
                    : "请填写完整配置并点击「测试连接」，验证通过后即可开启 AI 纪要。"
                ClerkInlineTipBanner(tone: .info, message: bannerMessage)
            }
        }
    }

    @ViewBuilder
    private var remoteAPIConfigControls: some View {
        Picker("模型服务商", selection: aiProviderBinding) {
            ForEach(AIProviderPreset.allCases) { preset in
                Text(preset.displayName).tag(preset)
            }
        }

        if let fixedURL = viewModel.config.ai.provider.fixedBaseURL {
            LabeledContent("Base URL") {
                Text(fixedURL)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } else {
            TextField(
                "Base URL",
                text: $viewModel.config.ai.baseURL,
                prompt: Text("https://your-endpoint.example.com/v1")
            )
            .focused($focusedField, equals: .baseURL)
            .onSubmit {
                viewModel.autoSaveNow()
            }
        }

        LabeledContent("API Key") {
            RevealableSecretField(
                text: $viewModel.aiAPIKey,
                prompt: "请输入 API Key",
                onCommit: { viewModel.autoSaveNow() }
            )
        }

        TextField(
            "模型名称",
            text: $viewModel.config.ai.model,
            prompt: Text(viewModel.config.ai.provider.modelPlaceholder)
        )
        .focused($focusedField, equals: .model)
        .onSubmit {
            viewModel.autoSaveNow()
        }

        testConnectionRow(isDisabled: viewModel.isTestingAI || !viewModel.hasCompleteAICredentials)
    }

    private var localAgentProviderBinding: Binding<LocalAgentProvider> {
        Binding(
            get: { viewModel.config.ai.localAgent.provider },
            set: { viewModel.selectLocalAgentProvider($0) }
        )
    }

    private var localAgentModelSelectionBinding: Binding<String> {
        let cliDefaultToken = "__cli_default__"
        let customToken = "__custom__"
        return Binding(
            get: {
                let local = viewModel.config.ai.localAgent
                if showCustomAgentModelField {
                    return customToken
                }
                if local.followCLIDefaultModel {
                    return cliDefaultToken
                }
                let effective = local.effectiveModel ?? ""
                if effective.isEmpty {
                    return cliDefaultToken
                }
                if viewModel.availableLocalAgentModels.contains(where: { $0.id == effective }) {
                    return effective
                }
                return customToken
            },
            set: { newValue in
                if newValue == cliDefaultToken {
                    showCustomAgentModelField = false
                    viewModel.selectLocalAgentModel(id: nil, followCLIDefault: true)
                } else if newValue == customToken {
                    showCustomAgentModelField = true
                } else {
                    showCustomAgentModelField = false
                    viewModel.selectLocalAgentModel(id: newValue, followCLIDefault: false)
                }
            }
        )
    }

    private var localAgentEffortBinding: Binding<LocalAgentReasoningEffort> {
        Binding(
            get: { viewModel.config.ai.localAgent.reasoningEffort },
            set: { viewModel.selectLocalAgentReasoningEffort($0) }
        )
    }

    private func localAgentModelOptionLabel(_ option: LocalAgentModelOption, provider: LocalAgentProvider) -> String {
        if option.id == provider.recommendedDefaultModel {
            return "\(option.displayName)（推荐）"
        }
        return option.displayName
    }

    @ViewBuilder
    private var localAgentConfigControls: some View {
        let provider = viewModel.config.ai.localAgent.provider

        Picker("本地 Agent", selection: localAgentProviderBinding) {
            ForEach(LocalAgentProvider.allCases) { item in
                Text(item.displayName).tag(item)
            }
        }
        .onChange(of: provider) { _, _ in
            showCustomAgentModelField = false
        }

        if viewModel.isDetectingLocalAgent {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在检测本地 Agent 环境…")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.secondary)
            }
        } else if let detectedPath = viewModel.localAgentDetectedPath {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label(
                        "已检测到 \(viewModel.localAgentDetectedVersion ?? provider.binaryName)",
                        systemImage: viewModel.localAgentVersionOutdated
                            ? "exclamationmark.triangle.fill"
                            : "checkmark.circle.fill"
                    )
                    .font(ClerkDesign.Typography.helperTextMedium)
                    .foregroundStyle(viewModel.localAgentVersionOutdated ? .orange : .green)

                    Text(detectedPath)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)

                    Spacer()

                    Button("在终端更新") {
                        viewModel.openLocalAgentCommandInTerminal(action: .update)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                    .help("打开系统终端运行：\(provider.updateCommand)")

                    Button("重新检测") {
                        Task { await viewModel.refreshLocalAgentDetection() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }

                if viewModel.localAgentVersionOutdated {
                    ClerkInlineTipBanner(
                        tone: .warning,
                        message: "当前 \(provider.displayName) CLI 版本偏旧（建议 ≥ \(provider.minimumRecommendedVersion ?? "")），在三方 API 鉴权等场景下可能出现 401 兼容问题，建议先更新。",
                        actionTitle: "在终端更新"
                    ) {
                        viewModel.openLocalAgentCommandInTerminal(action: .update)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ClerkInlineTipBanner(
                    tone: .info,
                    message: "未检测到 \(provider.displayName) CLI（\(provider.binaryName)）。点击「在终端安装」或复制命令到终端运行；安装后在终端执行 `\(provider.loginCommand)` 完成登录，再点「重新检测」。"
                )

                HStack(spacing: 8) {
                    Spacer()

                    Button("在终端安装") {
                        viewModel.openLocalAgentCommandInTerminal(action: .install)
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                    .help("打开系统终端运行：\(provider.installCommand)")

                    Button("复制命令") {
                        viewModel.copyToClipboard(provider.installCommand)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)

                    Button("重新检测") {
                        Task { await viewModel.refreshLocalAgentDetection() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }
            }
        }

        if let feedback = viewModel.localAgentTerminalFeedback {
            ClerkInlineTipBanner(tone: .info, message: feedback)
        }

        if viewModel.localAgentDetectedPath != nil {
            HStack(spacing: 8) {
                Picker(selection: localAgentModelSelectionBinding) {
                    ForEach(viewModel.availableLocalAgentModels) { option in
                        Text(localAgentModelOptionLabel(option, provider: provider))
                            .tag(option.id)
                    }
                    if let cliDefault = viewModel.localAgentModelCatalog?.cliDefaultModel, !cliDefault.isEmpty {
                        Text("跟随 CLI 默认（\(cliDefault)）").tag("__cli_default__")
                    } else {
                        Text("跟随 CLI 默认").tag("__cli_default__")
                    }
                    Text("自定义模型…").tag("__custom__")
                } label: {
                    ClerkLabelWithTip(
                        title: "推理模型",
                        summary: "自动探测当前 \(provider.binaryName) 账号或配置下可用的模型列表。",
                        detail: provider == .antigravity
                            ? "默认推荐 Gemini Helium（全订阅档位可用、速度快且额度消耗低）。"
                            : "默认跟随你在 codex 中的配置；若已配置自定义模型也会自动出现在下拉列表中。"
                    )
                }

                if viewModel.isLoadingLocalAgentModels {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await viewModel.refreshLocalAgentModels() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.clerkSubtleIcon)
                    .help("重新读取 \(provider.binaryName) 可用模型列表")
                }
            }

            if localAgentModelSelectionBinding.wrappedValue == "__custom__" {
                LabeledContent {
                    TextField(
                        "",
                        text: Binding(
                            get: { viewModel.config.ai.localAgent.model },
                            set: { newValue in
                                viewModel.config.ai.localAgent.followCLIDefaultModel = false
                                viewModel.config.ai.localAgent.model = newValue
                                viewModel.aiTestResult = nil
                            }
                        ),
                        prompt: Text(provider == .antigravity ? "例如 gemini-helium" : "例如 gpt-5")
                    )
                    .focused($focusedField, equals: .agentModel)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
                } label: {
                    ClerkLabelWithTip(
                        title: "自定义模型 ID",
                        summary: provider == .codex
                            ? "向 codex 传递 -m 参数指定模型。"
                            : "向 agy 传递 --model 参数指定模型。"
                    )
                }
            }

            let efforts = viewModel.availableLocalAgentEfforts
            if efforts == [.cliDefault] {
                LabeledContent {
                    Text("跟随 CLI 默认（当前模型不支持单独调节）")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.secondary)
                } label: {
                    ClerkLabelWithTip(
                        title: "思考级别",
                        summary: "控制模型在纪要与声纹归并时的推理深度。",
                        detail: "当前所选模型不区分思考级别。"
                    )
                }
            } else {
                Picker(selection: localAgentEffortBinding) {
                    ForEach(efforts) { effort in
                        Text(effort.displayName).tag(effort)
                    }
                } label: {
                    ClerkLabelWithTip(
                        title: "思考级别",
                        summary: "控制模型在纪要与声纹归并时的推理深度，选项随所选模型动态适配。",
                        detail: "「低」最快最省额度；「中」兼顾速度与多人声纹归并质量；「高」适合极复杂会议。"
                    )
                }
            }
        }

        if provider.supportsMCPToggle {
            Toggle(isOn: $viewModel.config.ai.localAgent.allowMCPTools) {
                ClerkLabelWithTip(
                    title: "允许调用扩展工具（MCP）",
                    summary: "允许本地 Agent 按其本机配置调用已启用的外部扩展工具或技能补充上下文。",
                    caution: "开启后处理耗时可能增加；请仅在信任已配置工具的前提下开启。"
                )
            }
            .onChange(of: viewModel.config.ai.localAgent.allowMCPTools) { _, _ in
                viewModel.autoSaveNow()
            }

            if viewModel.config.ai.localAgent.allowMCPTools {
                ClerkInlineTipBanner(
                    tone: .warning,
                    message: "已开启扩展工具（MCP）：Agent 将在沙箱内按你的本机配置调用工具，处理耗时可能增加。"
                )
            }
        }

        testConnectionRow(
            isDisabled: viewModel.isTestingAI || viewModel.localAgentDetectedPath == nil
        )
    }

    private func testConnectionRow(isDisabled: Bool) -> some View {
        HStack {
            Button("测试连接") {
                Task {
                    await viewModel.testAIConnection()
                }
            }
            .buttonStyle(.clerkSecondary)
            .disabled(isDisabled)

            if viewModel.isTestingAI {
                ProgressView().controlSize(.small)
            } else if let result = viewModel.aiTestResult {
                Text(result)
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(result.contains("成功") ? .green : .red)
            } else if viewModel.isAIConnectionVerified {
                Label("当前配置已通过连接验证", systemImage: "checkmark.circle.fill")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.green)
            }
        }
    }

    private var glossarySection: some View {
        Section("常用专有名词词表（ASR 纠错参考与保护）") {
            HStack {
                let count = viewModel.config.ai.domainGlossary.count
                Text(count > 0 ? "已配置 \(count) 个词条" : "未配置")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (count > 0 ? Color.accentColor : Color.secondary).opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(count > 0 ? Color.accentColor : Color.secondary)

                ClerkInfoTip(
                    title: "常用专有名词词表",
                    summary: "填写团队人名、别名职务、产品名、项目名或行业术语，支持逗号、顿号或换行分隔。",
                    detail: "云端模型 API 与本地 Agent 会在 ASR 纠错与参会人角色推断中统一参考此词表，并保护标准词不被误替换。"
                )

                Spacer()

                Button("清空") {
                    glossaryDraft = ""
                    viewModel.config.ai.domainGlossary = []
                    viewModel.autoSaveNow()
                }
                .buttonStyle(.clerkSecondary)
                .controlSize(.small)
                .disabled(viewModel.config.ai.domainGlossary.isEmpty && glossaryDraft.isEmpty)
            }

            TextEditor(text: $glossaryDraft)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 80, maxHeight: 120)
                .padding(4)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
                .focused($focusedField, equals: .glossary)
                .onChange(of: glossaryDraft) { _, newValue in
                    guard hasLoadedGlossary else { return }
                    let parsed = AIConfig.parseDomainGlossary(newValue)
                    if parsed != viewModel.config.ai.domainGlossary {
                        viewModel.config.ai.domainGlossary = parsed
                    }
                }

            Toggle(isOn: archiveReadAccessBinding) {
                ClerkLabelWithTip(
                    title: "允许参考历史纪要（只读）",
                    summary: "允许 AI 在角色推断与纪要时只读参考近期历史会议纪要摘要索引，更容易识别熟人称呼与项目背景（云端 API 与本地 Agent 通用）。",
                    detail: "仅提取有容量上限的历史摘要索引（自动排除对话实录与调试目录），不会授予归档目录写入或遍历权限。",
                    badge: "只读"
                )
            }
        }
        .disabled(!viewModel.isAISummaryEnabled)
    }

    private var archiveReadAccessBinding: Binding<Bool> {
        Binding(
            get: { viewModel.config.ai.allowArchiveReadAccess },
            set: { newValue in
                viewModel.config.ai.allowArchiveReadAccess = newValue
                viewModel.config.ai.localAgent.allowArchiveReadAccess = newValue
                viewModel.autoSaveNow()
            }
        )
    }

    private var summaryPromptSection: some View {
        Section("会议纪要提示词（支持自定义）") {
            HStack {
                let isCustom = viewModel.config.ai.isUsingCustomSummaryPrompt
                Text(isCustom ? "已自定义" : "系统默认")
                    .font(.caption2.bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (isCustom ? Color.accentColor : Color.secondary).opacity(0.14),
                        in: Capsule()
                    )
                    .foregroundStyle(isCustom ? Color.accentColor : Color.secondary)

                ClerkInfoTip(
                    title: "会议纪要提示词",
                    summary: "自定义「会议纪要（文档 2）」的风格、重点与结构偏好。",
                    detail: "阶段 1–3（ASR 纠错、角色判定、段落合并）由系统托管以保证稳定与高保真；输出格式协议会自动附加在提示词末尾。"
                )

                Spacer()

                Button("恢复默认") {
                    viewModel.config.ai.customSummaryPrompt = nil
                    viewModel.autoSaveNow()
                }
                .buttonStyle(.clerkSecondary)
                .controlSize(.small)
                .disabled(!isCustom)
            }

            TextEditor(text: summaryPromptBinding)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 160, maxHeight: 220)
                .padding(4)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
                .focused($focusedField, equals: .summaryPrompt)
        }
        .disabled(!viewModel.isAISummaryEnabled)
    }

    private var advancedAISection: some View {
        Section {
            ClerkDisclosureHeader(title: "高级选项", isExpanded: $showAdvanced)
            if showAdvanced {
                if viewModel.config.ai.executionMode == .remoteAPI {
                    HStack {
                        ClerkLabelWithTip(
                            title: "长文本分片字符上限",
                            summary: "控制单次发给 AI 进行纠错的分片最大字符数。",
                            detail: "数值越小并发分片越多、单次响应更快；数值越大上下文更完整，但需要模型支持更长输出。"
                        )
                        Spacer()
                        TextField("15000", value: $viewModel.config.ai.chunkCharacterLimit, format: .number)
                            .frame(width: 90)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .chunkLimit)
                            .onSubmit {
                                viewModel.autoSaveNow()
                            }
                    }
                } else {
                    let provider = viewModel.config.ai.localAgent.provider
                    LabeledContent {
                        TextField(
                            "",
                            text: $viewModel.config.ai.localAgent.customBinaryPath,
                            prompt: Text(provider.defaultBinaryExamplePath)
                        )
                        .focused($focusedField, equals: .agentBinaryPath)
                        .onSubmit {
                            viewModel.autoSaveNow()
                            Task { await viewModel.refreshLocalAgentDetection() }
                        }
                    } label: {
                        ClerkLabelWithTip(
                            title: "自定义 CLI 路径（可选）",
                            summary: "仅当 \(provider.binaryName) 未安装在默认目录（如 ~/.local/bin 或 /opt/homebrew/bin）时才需要填写。",
                            detail: "留空时 Clerk 会自动探测系统常见安装位置。"
                        )
                    }

                    HStack {
                        ClerkLabelWithTip(
                            title: "执行超时上限（秒）",
                            summary: "单条录音交给本地 Agent 纪要的最长等待时间，范围 60–1800 秒。",
                            detail: "超时后会自动终止子进程并标记失败，你可以随时重试或切回云端 API。"
                        )
                        Spacer()
                        TextField(
                            "600",
                            value: $viewModel.config.ai.localAgent.timeoutSeconds,
                            format: .number
                        )
                        .frame(width: 90)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .agentTimeout)
                        .onSubmit {
                            viewModel.config.ai.localAgent.timeoutSeconds = max(60, min(1800, viewModel.config.ai.localAgent.timeoutSeconds))
                            viewModel.autoSaveNow()
                        }
                    }
                }
            }
        }
    }

    private var summaryPromptBinding: Binding<String> {
        Binding(
            get: { viewModel.config.ai.effectiveSummaryPrompt },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let defaultTrimmed = DefaultAIPrompts.summarySynthesisInstructions
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                viewModel.config.ai.customSummaryPrompt = (trimmed.isEmpty || trimmed == defaultTrimmed) ? nil : newValue
            }
        )
    }
}

// MARK: - 4. 推送配置

struct PushSettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var selectedProvider: PushProvider = .localDirectory
    @State private var userLookupQuery = ""
    @State private var copiedPermissions = false
    @State private var showGuide = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case appID
        case appSecret
        case receiveID
        case folderToken
        case localDirectoryPath
    }

    private var botChatPickerBinding: Binding<String> {
        Binding(
            get: { viewModel.config.feishu.receiveID },
            set: { newValue in
                viewModel.config.feishu.receiveID = newValue
                viewModel.autoSaveNow()
            }
        )
    }

    private var folderTokenBinding: Binding<String> {
        Binding(
            get: { viewModel.config.feishu.rootFolderToken },
            set: { newValue in
                viewModel.config.feishu.rootFolderToken = FeishuSetupHelper.normalizeArchiveTargetInput(newValue)
            }
        )
    }

    private func providerEnabledBinding(for provider: PushProvider) -> Binding<Bool> {
        Binding(
            get: { viewModel.config.isPushProviderEnabled(provider) },
            set: { newValue in
                viewModel.config.setPushProvider(provider, enabled: newValue)
                viewModel.autoSaveNow()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if PushProvider.allCases.count > 1 {
                providerTabBar
                Divider()
            }

            Form {
                switch selectedProvider {
                case .feishu:
                    feishuSections
                case .localDirectory:
                    localDirectorySections
                }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            if let firstEnabled = viewModel.config.enabledPushProviders.first {
                selectedProvider = firstEnabled
            }
        }
        .onChange(of: focusedField) { oldValue, newValue in
            if oldValue != nil && oldValue != newValue {
                viewModel.autoSaveNow()
            }
        }
        .onDisappear {
            Task { await viewModel.flushAutoSave() }
        }
    }

    private var providerTabBar: some View {
        HStack(spacing: 8) {
            ForEach(PushProvider.allCases) { provider in
                let isSelected = selectedProvider == provider
                let isEnabled = viewModel.config.isPushProviderEnabled(provider)

                Button {
                    selectedProvider = provider
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isEnabled ? Color.green : Color.secondary.opacity(0.35))
                            .frame(width: 7, height: 7)
                        Text(provider.displayName)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.clerkSelectableTab(isSelected: isSelected))
            }

            Spacer()

            HStack(spacing: 6) {
                let enabled = viewModel.config.enabledPushProviders
                if !enabled.isEmpty {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("当前启用：\(enabled.map(\.displayName).joined(separator: "、"))")
                        .font(ClerkDesign.Typography.helperTextMedium)
                        .foregroundStyle(.secondary)
                } else {
                    Text("未启用推送")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.secondary)
                }
            }
            .help("支持同时启用多个推送渠道，各渠道独立投递")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var feishuSections: some View {
        Section("接入方式") {
            Toggle(isOn: providerEnabledBinding(for: .feishu)) {
                ClerkLabelWithTip(
                    title: "启用飞书推送",
                    summary: "录音完成 AI 纪要后自动归档飞书云文档并推送文档链接。",
                    detail: "可与「本地目录」等其他推送渠道同时启用，各渠道互不影响。"
                )
            }
        }

        selfBuiltAppSections
            .disabled(!viewModel.config.isPushProviderEnabled(.feishu))
    }

    @ViewBuilder
    private var localDirectorySections: some View {
        Section("接入方式") {
            Toggle(isOn: providerEnabledBinding(for: .localDirectory)) {
                ClerkLabelWithTip(
                    title: "启用本地目录推送",
                    summary: "录音完成 AI 纪要后，将标准 Markdown 会议纪要平铺导出到指定目录。",
                    detail: "可与「飞书」等其他推送渠道同时启用，各渠道互不影响。"
                )
            }

            Text("写入的是标准 Markdown 语法的纯净会议纪要文档，适用于 Obsidian、Logseq、本地笔记库或网盘同步目录等；不包含对话实录、原始音频与调试日志。默认平铺写入目标目录，同名文件自动追加 _2、_3 序号且不覆盖已有内容，也不会随 Clerk 删除或重跑而移除。")
                .font(ClerkDesign.Typography.helperText)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        Section("目标目录") {
            HStack {
                TextField("目标目录路径", text: $viewModel.config.localDirectoryPush.directoryPath, prompt: Text("~/Documents/Vault/Meetings"))
                    .focused($focusedField, equals: .localDirectoryPath)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
                Button("选择…") {
                    chooseLocalDirectoryPushFolder()
                }
                .buttonStyle(.clerkSecondary)
                Button("打开") {
                    viewModel.openLocalDirectoryPushFolder()
                }
                .buttonStyle(.clerkSecondary)
                .disabled(viewModel.config.localDirectoryPush.directoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.localDirectoryPushValidationError != nil)
            }

            if viewModel.config.isPushProviderEnabled(.localDirectory),
               let error = viewModel.localDirectoryPushValidationError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!viewModel.config.isPushProviderEnabled(.localDirectory))
    }

    private func chooseLocalDirectoryPushFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            viewModel.config.localDirectoryPush.directoryPath = url.path
            viewModel.autoSaveNow()
        }
    }

    @ViewBuilder
    private var selfBuiltAppSections: some View {
        Section("1. 应用凭证与权限") {
            HStack(spacing: 10) {
                Button("打开飞书开放平台") {
                    viewModel.openFeishuOpenPlatform()
                }
                .buttonStyle(.clerkSecondary)

                Button(copiedPermissions ? "已复制权限 JSON ✓" : "复制一键导入权限 JSON") {
                    viewModel.copyFeishuPermissionsJSON()
                    copiedPermissions = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedPermissions = false
                    }
                }
                .buttonStyle(.clerkSecondary)
            }

            TextField("App ID", text: $viewModel.config.feishu.appID, prompt: Text("cli_xxx"))
                .focused($focusedField, equals: .appID)
                .onSubmit {
                    viewModel.autoSaveNow()
                }

            SecureField("App Secret", text: $viewModel.feishuAppSecret)
                .focused($focusedField, equals: .appSecret)
                .onSubmit {
                    viewModel.autoSaveNow()
                }

            HStack {
                Button("验证凭证") {
                    Task {
                        await viewModel.verifyFeishuCredentials()
                    }
                }
                .buttonStyle(.clerkSecondary)
                .disabled(viewModel.isVerifyingFeishu)

                if viewModel.isVerifyingFeishu {
                    ProgressView().controlSize(.small)
                } else if let result = viewModel.feishuVerifyResult {
                    Text(result)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(result.contains("成功") ? .green : .red)
                }
            }
        }

        Section("2. 自动选择推送目标") {
            Picker("接收目标类型", selection: $viewModel.config.feishu.receiveIDType) {
                Text("个人私聊 (open_id)").tag(FeishuReceiveIDType.openID)
                Text("群聊 (chat_id)").tag(FeishuReceiveIDType.chatID)
            }
            .onChange(of: viewModel.config.feishu.receiveIDType) { _, _ in
                viewModel.autoSaveNow()
            }

            if viewModel.config.feishu.receiveIDType == .openID {
                HStack {
                    TextField("输入手机号或飞书邮箱", text: $userLookupQuery, prompt: Text("138xxxx 或 name@company.com"))
                    Button("自动查找 ID") {
                        Task { await viewModel.lookupFeishuUser(identifier: userLookupQuery) }
                    }
                    .buttonStyle(.clerkSecondary)
                    .disabled(viewModel.isLookingUpFeishuUser || userLookupQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if viewModel.isLookingUpFeishuUser {
                        ProgressView().controlSize(.small)
                    }
                }

                if let lookupResult = viewModel.feishuUserLookupResult {
                    Text(lookupResult)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(lookupResult.contains("open_id") ? .green : .red)
                }

                TextField("接收人 open_id（自动填入，也可手填）", text: $viewModel.config.feishu.receiveID, prompt: Text("ou_xxx"))
                    .focused($focusedField, equals: .receiveID)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
            } else {
                HStack {
                    Button("拉取机器人所在群聊") {
                        Task { await viewModel.loadFeishuBotChats() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .disabled(viewModel.isLoadingFeishuChats)

                    if viewModel.isLoadingFeishuChats {
                        ProgressView().controlSize(.small)
                    } else if !viewModel.feishuBotChats.isEmpty {
                        Text("找到 \(viewModel.feishuBotChats.count) 个群")
                            .font(ClerkDesign.Typography.helperText)
                            .foregroundStyle(.secondary)
                    }
                }

                if let chatsError = viewModel.feishuChatsError {
                    Text(chatsError)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.red)
                }

                if !viewModel.feishuBotChats.isEmpty {
                    Picker("选择目标群聊", selection: botChatPickerBinding) {
                        ForEach(viewModel.feishuBotChats) { chat in
                            Text(chat.name).tag(chat.id)
                        }
                    }
                }

                TextField("群聊 chat_id（自动填入，也可手填）", text: $viewModel.config.feishu.receiveID, prompt: Text("oc_xxx"))
                    .focused($focusedField, equals: .receiveID)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
            }
        }

        Section("3. 云文档归档目录（云盘文件夹或知识库节点）") {
            HStack {
                if viewModel.config.feishu.rootFolderToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("一键创建「Clerk 归档」目录并授权给我") {
                        Task { await viewModel.autoSetupFeishuArchiveFolder() }
                    }
                    .buttonStyle(.clerkPrimary)
                    .disabled(viewModel.isSettingUpFeishuFolder)
                } else {
                    Button("一键创建「Clerk 归档」目录并授权给我") {
                        Task { await viewModel.autoSetupFeishuArchiveFolder() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .disabled(viewModel.isSettingUpFeishuFolder)
                }

                if viewModel.isSettingUpFeishuFolder {
                    ProgressView().controlSize(.small)
                }
            }

            if let folderResult = viewModel.feishuFolderSetupResult {
                HStack(spacing: 8) {
                    Text(folderResult)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(folderResult.contains("失败") ? .red : .green)
                    if let folderURL = viewModel.feishuCreatedFolderURL {
                        Button("在飞书中打开目录") {
                            viewModel.openFeishuDoc(urlString: folderURL)
                        }
                        .buttonStyle(.clerkLink)
                        .font(ClerkDesign.Typography.helperText)
                    }
                }
            }

            TextField(
                "或直接粘贴云盘文件夹 / 知识库链接 / folder_token",
                text: folderTokenBinding,
                prompt: Text("https://xxx.feishu.cn/drive/folder/... 或 /wiki/...")
            )
            .focused($focusedField, equals: .folderToken)
            .onSubmit {
                viewModel.autoSaveNow()
            }

            switch viewModel.feishuArchiveTargetParseResult {
            case .empty:
                EmptyView()
            case .valid(.driveFolder):
                EmptyView()
            case .valid(.wikiNode):
                Label(
                    "已识别为飞书知识库节点，将按 yyyy-MM 自动创建月份子节点并归档。请确保应用已开通 wiki:wiki 权限，并已添加为该知识空间成员或管理员。",
                    systemImage: "info.circle"
                )
                .font(ClerkDesign.Typography.helperText)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            case let .invalid(message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(ClerkDesign.Typography.helperText)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        Section("4. 发送测试") {
            HStack {
                Button("发送测试消息") {
                    Task {
                        await viewModel.sendTestFeishuMessage()
                    }
                }
                .buttonStyle(.clerkSecondary)
                .disabled(viewModel.isTestingFeishu)

                if viewModel.isTestingFeishu {
                    ProgressView().controlSize(.small)
                } else if let result = viewModel.feishuTestResult {
                    Text(result)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(result.contains("成功") ? .green : .red)
                }
            }

            ClerkDisclosureHeader(title: "简明建应用步骤（首次约 2 分钟）", isExpanded: $showGuide)
            if showGuide {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 点击「打开飞书开放平台」创建企业自建应用，并开启「机器人」能力，复制 App ID 与 App Secret 填入上方。")
                    Text("2. 点击上方「复制一键导入权限 JSON」，在飞书后台「权限管理 → 批量导入权限」粘贴并发布应用。")
                    Text("3. 回到本页使用第 2、3 步的「自动查找 ID」和「一键创建目录」，或直接粘贴云盘文件夹 / 知识库节点链接（使用知识库时需将应用机器人添加为该知识空间成员）。")
                }
                .font(ClerkDesign.Typography.helperText)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
        }
    }
}
