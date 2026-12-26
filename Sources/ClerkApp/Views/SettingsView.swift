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

                Picker("防休眠策略", selection: $viewModel.config.powerMode) {
                    Text("省电唤醒补扫模式（推荐 MacBook）")
                        .tag(PowerMode.powerSavingWakeRescan)
                    Text("实时自动化模式（推荐插电 Mac mini）")
                        .tag(PowerMode.realtimeAlwaysOn)
                }
                .onChange(of: viewModel.config.powerMode) { _, _ in
                    viewModel.autoSaveNow()
                }

                Text(
                    viewModel.config.powerMode == .realtimeAlwaysOn
                        ? "运行期间阻止系统进入深度休眠（允许熄屏），确保 iCloud 同步后秒级触发。"
                        : "仅在队列有活跃任务时防休眠；唤醒时自动补扫休眠期间同步的新录音。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("本地归档") {
                HStack {
                    TextField("本地 Markdown 归档目录", text: $viewModel.config.localArchiveDirectory)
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
            }

            Section("调试模式（Debug）") {
                Toggle("开启 Debug 调试文档输出", isOn: $viewModel.config.debugModeEnabled)
                    .onChange(of: viewModel.config.debugModeEnabled) { _, _ in
                        viewModel.autoSaveNow()
                    }

                Text("开启后，每次处理录音都会在该录音工作目录的 debug 子目录中生成 01_asr.log、02a_diarization_speech_swift.log、02b_diarization_argmax.log、03_aligned.log、04_compressed_input.log、05_llm_io.log 与 06_final_artifact.log 纯文本调试日志，便于排查转写、双引擎说话人分离、对齐与大模型输入输出效果。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("打开归档根目录") {
                        viewModel.openArchiveDirectory()
                    }
                    .buttonStyle(.clerkSecondary)
                }
            }

            Section("诊断日志") {
                if let report = viewModel.lastScanReport {
                    HStack {
                        Text("最近扫描语音备忘录")
                            .font(.subheadline)
                        Spacer()
                        Text(RecordingDisplay.formatDate(report.scannedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("本地音频 \(report.activeDiscoveredCount) 条 · 数据库记录 \(report.activeDatabaseRecords)/\(report.totalDatabaseRecords) 条 · 待下载 \(report.cloudPending.count) 条 · 跳过 \(report.skippedEntries.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("尚无本次运行的扫描统计，点击「我的录音」右上角刷新即可生成。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("导出的诊断报告会自动脱敏 API Key、App Secret 与会议原文。")
                        .font(.caption)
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
                    Toggle("文件哈希变更时重新处理（二次裁剪兼容）", isOn: $viewModel.config.reprocessOnHashChange)
                        .onChange(of: viewModel.config.reprocessOnHashChange) { _, _ in
                            viewModel.autoSaveNow()
                        }
                }
            }

            Section("关于书记员") {
                HStack(spacing: 14) {
                    AppIconProvider.swiftUIImage
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"
                        Text("Clerk（书记员）")
                            .font(.headline)
                        Text("v\(appVersion) · Pure Swift · Native macOS 14+")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("未签名分发提示：若首次打开提示“已损坏或无法验证开发者”，请在终端执行：xattr -cr /Applications/Clerk.app")
                    .font(.caption)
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
                .font(.caption)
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

                Toggle("启用字词级时间戳对齐", isOn: $viewModel.config.enableForcedAligner)
                    .onChange(of: viewModel.config.enableForcedAligner) { _, _ in
                        viewModel.autoSaveNow()
                    }

                Text("开启字词级时间戳对齐可显著提升说话人与字幕分段匹配的精准度。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

                    Picker("Worker 内存管理模式", selection: workerResidentBinding) {
                        Text("懒加载 + 空闲超时自动退出（释放内存）").tag(false)
                        Text("常驻内存不卸载").tag(true)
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

// MARK: - 3. AI 总结

struct RemoteAISettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showAdvanced = false
    @State private var glossaryDraft = ""
    @State private var hasLoadedGlossary = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case baseURL
        case model
        case glossary
        case summaryPrompt
        case chunkLimit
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
            Section("AI 模型配置") {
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

                HStack {
                    Button("测试连接") {
                        Task {
                            await viewModel.testAIConnection()
                        }
                    }
                    .buttonStyle(.clerkSecondary)
                    .disabled(viewModel.isTestingAI || !viewModel.hasCompleteAICredentials)

                    if viewModel.isTestingAI {
                        ProgressView().controlSize(.small)
                    } else if let result = viewModel.aiTestResult {
                        Text(result)
                            .font(.caption)
                            .foregroundStyle(result.contains("成功") ? .green : .red)
                    } else if viewModel.isAIConnectionVerified {
                        Label("当前配置已通过连接验证", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                Toggle("启用 AI 总结", isOn: aiSummaryEnabledBinding)
                    .disabled(!viewModel.isAIConnectionVerified)

                Text(
                    viewModel.isAIConnectionVerified
                        ? (viewModel.isAISummaryEnabled
                            ? "已启用：转写完成后将调用当前模型生成会议总结；关闭后仅保留本地转写。"
                            : "已关闭：当前仅使用本地模型转写，不会向远端发送文本。")
                        : "请填写完整信息并点击「测试连接」验证通过。验证成功后将自动解锁并默认开启 AI 总结。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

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

                Text("填写团队人名、产品名、项目名或行业术语（支持逗号、顿号或换行分隔）。AI 纠错阶段会优先参考这些词条，并保护它们不被误替换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!viewModel.isAISummaryEnabled)

            Section("会议总结提示词（支持自定义）") {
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

                Text("阶段 1–3（ASR 纠错、角色判定、段落合并）已改为结构化原语由系统托管以保证稳定与准确；此处仅调整「会议总结（文档 2）」的风格与结构偏好，输出格式协议会自动附加在末尾。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!viewModel.isAISummaryEnabled)

            Section {
                ClerkDisclosureHeader(title: "高级选项", isExpanded: $showAdvanced)
                if showAdvanced {
                    HStack {
                        Text("长文本分片字符上限")
                        Spacer()
                        TextField("15000", value: $viewModel.config.ai.chunkCharacterLimit, format: .number)
                            .frame(width: 90)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .chunkLimit)
                            .onSubmit {
                                viewModel.autoSaveNow()
                            }
                    }
                }
            }
            .disabled(!viewModel.isAISummaryEnabled)
        }
        .formStyle(.grouped)
        .onAppear {
            glossaryDraft = viewModel.config.ai.formattedDomainGlossary
            hasLoadedGlossary = true
        }
        .onChange(of: viewModel.config.ai.domainGlossary) { _, newValue in
            if AIConfig.parseDomainGlossary(glossaryDraft) != newValue {
                glossaryDraft = viewModel.config.ai.formattedDomainGlossary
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
    @State private var selectedProvider: PushProvider = .feishu
    @State private var userLookupQuery = ""
    @State private var copiedPermissions = false
    @State private var showGuide = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case webhookURL
        case webhookSecret
        case appID
        case appSecret
        case receiveID
        case folderToken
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
                viewModel.config.feishu.rootFolderToken = FeishuSetupHelper.extractFolderToken(from: newValue)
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
                }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            if let active = viewModel.config.activePushProvider {
                selectedProvider = active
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
                if let active = viewModel.config.activePushProvider {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                    Text("当前启用：\(active.displayName)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("未启用推送")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .help("多个推送工具互斥，同时仅可启用一个")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var feishuSections: some View {
        Section("接入方式") {
            Toggle("启用飞书推送", isOn: providerEnabledBinding(for: .feishu))

            Text("多个推送工具互斥，同时仅可启用一个推送工具；开启当前工具将自动关闭其他工具。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("模式", selection: $viewModel.config.feishu.mode) {
                Text("群机器人 Webhook（10 秒免建应用，仅推卡片）")
                    .tag(FeishuIntegrationMode.webhook)
                Text("自建应用（自动归档飞书云文档 + 推送卡片）")
                    .tag(FeishuIntegrationMode.selfBuiltApp)
            }
            .onChange(of: viewModel.config.feishu.mode) { _, _ in
                viewModel.feishuTestResult = nil
                viewModel.autoSaveNow()
            }
        }

        if viewModel.config.feishu.mode == .webhook {
            webhookSections
                .disabled(!viewModel.config.isPushProviderEnabled(.feishu))
        } else {
            selfBuiltAppSections
                .disabled(!viewModel.config.isPushProviderEnabled(.feishu))
        }
    }

    @ViewBuilder
    private var webhookSections: some View {
        Section("群机器人 Webhook 配置") {
            TextField(
                "Webhook 地址",
                text: $viewModel.config.feishu.webhookURL,
                prompt: Text("https://open.feishu.cn/open-apis/bot/v2/hook/...")
            )
            .focused($focusedField, equals: .webhookURL)
            .onSubmit {
                viewModel.autoSaveNow()
            }

            SecureField(
                "签名密钥（可选，仅在飞书开启签名校验时填写）",
                text: $viewModel.feishuWebhookSecret
            )
            .focused($focusedField, equals: .webhookSecret)
            .onSubmit {
                viewModel.autoSaveNow()
            }

            HStack {
                Button("发送测试卡片") {
                    Task {
                        await viewModel.sendTestFeishuCard()
                    }
                }
                .buttonStyle(.clerkSecondary)
                .disabled(viewModel.isTestingFeishu)

                if viewModel.isTestingFeishu {
                    ProgressView().controlSize(.small)
                } else if let result = viewModel.feishuTestResult {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(result.contains("成功") ? .green : .red)
                }
            }

            Text("在飞书群 → 右上角设置 → 群机器人 → 添加自定义机器人，复制 Webhook 地址粘贴即可，无需创建开放平台应用。")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                        .font(.caption)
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
                        .font(.caption)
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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let chatsError = viewModel.feishuChatsError {
                    Text(chatsError)
                        .font(.caption)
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

        Section("3. 云文档归档目录（自动创建或粘贴链接）") {
            HStack {
                if viewModel.config.feishu.rootFolderToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("一键创建「书记员归档」目录并授权给我") {
                        Task { await viewModel.autoSetupFeishuArchiveFolder() }
                    }
                    .buttonStyle(.clerkPrimary)
                    .disabled(viewModel.isSettingUpFeishuFolder)
                } else {
                    Button("一键创建「书记员归档」目录并授权给我") {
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
                        .font(.caption)
                        .foregroundStyle(folderResult.contains("失败") ? .red : .green)
                    if let folderURL = viewModel.feishuCreatedFolderURL {
                        Button("在飞书中打开目录") {
                            viewModel.openFeishuDoc(urlString: folderURL)
                        }
                        .buttonStyle(.clerkLink)
                        .font(.caption)
                    }
                }
            }

            TextField(
                "或直接粘贴飞书云盘文件夹链接 / folder_token",
                text: folderTokenBinding,
                prompt: Text("https://xxx.feishu.cn/drive/folder/fldcnXXXX")
            )
            .focused($focusedField, equals: .folderToken)
            .onSubmit {
                viewModel.autoSaveNow()
            }
        }

        Section("4. 发送测试") {
            HStack {
                Button("发送测试卡片") {
                    Task {
                        await viewModel.sendTestFeishuCard()
                    }
                }
                .buttonStyle(.clerkSecondary)
                .disabled(viewModel.isTestingFeishu)

                if viewModel.isTestingFeishu {
                    ProgressView().controlSize(.small)
                } else if let result = viewModel.feishuTestResult {
                    Text(result)
                        .font(.caption)
                        .foregroundStyle(result.contains("成功") ? .green : .red)
                }
            }

            ClerkDisclosureHeader(title: "简明建应用步骤（首次约 2 分钟）", isExpanded: $showGuide)
            if showGuide {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 点击「打开飞书开放平台」创建企业自建应用，并开启「机器人」能力，复制 App ID 与 App Secret 填入上方。")
                    Text("2. 点击上方「复制一键导入权限 JSON」，在飞书后台「权限管理 → 批量导入权限」粘贴并发布应用。")
                    Text("3. 回到本页使用第 2、3 步的「自动查找 ID」和「一键创建目录」，无需手动翻找任何 Token。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
        }
    }
}
