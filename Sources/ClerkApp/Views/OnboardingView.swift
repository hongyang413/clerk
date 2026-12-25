import AppKit
import ClerkCore
import ClerkWorkerKit
import SwiftUI

struct OnboardingView: View {
    @Bindable var viewModel: AppViewModel
    @State private var currentStep: OnboardingStep = .permission
    @State private var showFeishuSetup = false

    enum OnboardingStep: Int, CaseIterable, Identifiable {
        case permission = 1
        case models = 2
        case optionalSetup = 3

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .permission: return "系统权限"
            case .models: return "本地模型"
            case .optionalSetup: return "AI 与飞书（可选）"
            }
        }

        var isRequired: Bool {
            self != .optionalSetup
        }
    }

    private var canAdvanceFromPermission: Bool {
        viewModel.hasFullDiskAccess && viewModel.baselineInitialized
    }

    private var canAdvanceFromModels: Bool {
        viewModel.hasRequiredModelsReady
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            stepperBar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch currentStep {
                    case .permission:
                        permissionStepContent
                    case .models:
                        modelsStepContent
                    case .optionalSetup:
                        optionalSetupContent
                    }
                }
                .padding(24)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity)
            }

            Divider()
            footerBar
        }
        .onAppear {
            syncInitialStep()
        }
        .onChange(of: viewModel.hasFullDiskAccess) { _, granted in
            if !granted {
                currentStep = .permission
            }
        }
        .onChange(of: viewModel.hasRequiredModelsReady) { _, ready in
            if !ready && currentStep == .optionalSetup {
                currentStep = .models
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await viewModel.refreshPermissions()
            }
        }
        .task(id: currentStep == .permission && !viewModel.hasFullDiskAccess) {
            guard currentStep == .permission && !viewModel.hasFullDiskAccess else { return }
            while !Task.isCancelled && !viewModel.hasFullDiskAccess {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { break }
                await viewModel.refreshPermissions()
            }
        }
    }

    private func syncInitialStep() {
        if !canAdvanceFromPermission {
            currentStep = .permission
        } else if !canAdvanceFromModels {
            currentStep = .models
        } else {
            currentStep = .optionalSetup
        }
    }

    // MARK: - Header & Stepper

    private var header: some View {
        HStack(spacing: 14) {
            AppIconProvider.swiftUIImage
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text("欢迎使用书记员（Clerk）")
                    .font(.title2.bold())
                Text("完成以下必要准备后即可进入主工作台，全程仅需一次配置")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var stepperBar: some View {
        HStack(spacing: 16) {
            ForEach(OnboardingStep.allCases) { step in
                let completed = isStepCompleted(step)
                let isCurrent = currentStep == step

                Button {
                    if canNavigate(to: step) {
                        currentStep = step
                    }
                } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(stepBadgeColor(step: step, completed: completed, isCurrent: isCurrent))
                                .frame(width: 24, height: 24)
                            if completed && !isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            } else {
                                Text("\(step.rawValue)")
                                    .font(.caption.bold())
                                    .foregroundStyle(isCurrent || completed ? .white : .secondary)
                            }
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(step.title)
                                .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? .primary : .secondary)
                            Text(step.isRequired ? "必需" : "可选")
                                .font(.caption2)
                                .foregroundStyle(step.isRequired ? Color.accentColor : Color.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 10)
                }
                .buttonStyle(.clerkSelectableTab(isSelected: isCurrent))
                .disabled(!canNavigate(to: step))

                if step != .optionalSetup {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.02))
    }

    private func isStepCompleted(_ step: OnboardingStep) -> Bool {
        switch step {
        case .permission: return canAdvanceFromPermission
        case .models: return canAdvanceFromModels
        case .optionalSetup: return false
        }
    }

    private func canNavigate(to step: OnboardingStep) -> Bool {
        switch step {
        case .permission:
            return true
        case .models:
            return canAdvanceFromPermission
        case .optionalSetup:
            return canAdvanceFromPermission && canAdvanceFromModels
        }
    }

    private func stepBadgeColor(step: OnboardingStep, completed: Bool, isCurrent: Bool) -> Color {
        if completed && !isCurrent {
            return .green
        }
        if isCurrent {
            return .accentColor
        }
        return Color.primary.opacity(0.15)
    }

    // MARK: - Step 1: Permission

    private var permissionStepContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Label("授予「完全磁盘访问权限」", systemImage: "lock.shield")
                    .font(.headline)
                Text("书记员需要以只读方式访问 Apple 语音备忘录的本地目录，以便在 iCloud 同步新录音后自动完成转写。我们不会修改或删除你的任何原始录音。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button("打开系统设置") {
                    viewModel.openFullDiskAccessSettings()
                }
                .buttonStyle(.clerkPrimary)

                Button("立即检查") {
                    Task { await viewModel.refreshPermissions() }
                }
                .buttonStyle(.clerkSecondary)

                Spacer()

                Label(
                    viewModel.hasFullDiskAccess ? "已授权" : "等待授权（自动检测中…）",
                    systemImage: viewModel.hasFullDiskAccess ? "checkmark.circle.fill" : "clock"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(viewModel.hasFullDiskAccess ? .green : .orange)
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

            if viewModel.hasFullDiskAccess {
                VStack(alignment: .leading, spacing: 6) {
                    if viewModel.baselineInitialized {
                        Label(
                            "历史录音水位线已自动建立（已跳过 \(viewModel.baselineCount) 条存量录音）",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)

                        Text("为避免首次启用自动转写大量旧录音，存量记录已默认标记为「历史存量」。进入主工作台后，你可随时在「历史存量」列表中手动挑选单条补跑。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在扫描并建立历史录音水位线…")
                                .font(.callout)
                        }
                        Button("手动重试建立水位线") {
                            Task { await viewModel.initializeBaselineIfNeeded() }
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("操作指引：")
                        .font(.caption.bold())
                    Text("1. 点击上方「打开系统设置」跳转到「隐私与安全性 → 完全磁盘访问权限」。")
                    Text("2. 找到并开启「Clerk（书记员）」右侧开关；若列表中没有，请点击左下角「+」添加。")
                    Text("3. 授权完成后切回本窗口，系统会自动识别并解锁下一步。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    // MARK: - Step 2: Models

    private var modelsStepContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("准备本地语音识别模型", systemImage: "cpu")
                    .font(.headline)
                Text("以下两个本地模型均需准备就绪后才能进入主工作台。所有音频均在 Mac 本地完成转写与说话人分离，不会上传原始音频。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                ModelMirrorPickerView(viewModel: viewModel)
                DetectedLocalCachesBannerView(viewModel: viewModel)
                Divider()
                BuiltInDiarizerStatusRow(viewModel: viewModel)
                Divider()
                ForEach(ModelManager.userManagedSpecs, id: \.id) { spec in
                    ModelRowView(viewModel: viewModel, spec: spec)
                    if spec.id != ModelManager.userManagedSpecs.last?.id {
                        Divider()
                    }
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                Button("一键下载缺失模型") {
                    Task { await viewModel.downloadAllMissingModels() }
                }
                .buttonStyle(.clerkPrimary)
                .disabled(viewModel.areUserManagedModelsReady || viewModel.isDownloadingModels)

                Button("刷新状态") {
                    Task { await viewModel.refreshModelStatus() }
                }
                .buttonStyle(.clerkSecondary)

                Spacer()

                if viewModel.hasRequiredModelsReady {
                    Label("全部模型已就绪", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.green)
                } else {
                    Text("请先完成模型下载或离线导入")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Step 3: Optional AI & Feishu

    private var optionalSetupContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("配置 AI 纪要与飞书归档（可选）", systemImage: "sparkles")
                    .font(.headline)
                Text("本地 Markdown 归档已默认开启。你可以现在配置远端 AI（用于生成摘要、待办和文本纠错）及飞书推送，也可以先以「仅本地模式」进入，稍后在左侧设置中随时开启。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("AI 模型配置（可选）")
                    .font(.subheadline.bold())

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("模型服务商").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        Picker(
                            "",
                            selection: Binding(
                                get: { viewModel.config.ai.provider },
                                set: { viewModel.selectAIProvider($0) }
                            )
                        ) {
                            ForEach(AIProviderPreset.allCases) { preset in
                                Text(preset.displayName).tag(preset)
                            }
                        }
                        .labelsHidden()
                    }
                    GridRow {
                        Text("Base URL").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        if let fixedURL = viewModel.config.ai.provider.fixedBaseURL {
                            Text(fixedURL)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            TextField("https://your-endpoint.example.com/v1", text: $viewModel.config.ai.baseURL)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    GridRow {
                        Text("API Key").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        RevealableSecretField(
                            text: $viewModel.aiAPIKey,
                            prompt: "请输入 API Key",
                            roundedBorder: true
                        )
                    }
                    GridRow {
                        Text("模型名称").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                        TextField(viewModel.config.ai.provider.modelPlaceholder, text: $viewModel.config.ai.model)
                            .textFieldStyle(.roundedBorder)
                    }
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

                Toggle(
                    "启用 AI 总结",
                    isOn: Binding(
                        get: { viewModel.isAISummaryEnabled },
                        set: { isEnabled in
                            guard viewModel.isAIConnectionVerified else { return }
                            viewModel.config.localOnlyMode = !isEnabled
                        }
                    )
                )
                .disabled(!viewModel.isAIConnectionVerified)

                Text(
                    viewModel.isAIConnectionVerified
                        ? (viewModel.isAISummaryEnabled
                            ? "已启用 AI 总结；如只需本地转写可手动关闭。"
                            : "已关闭 AI 总结，当前仅本地转写。")
                        : "填写完整信息并点击「测试连接」验证通过后，将自动解锁并默认开启 AI 总结。"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 0) {
                ClerkDisclosureHeader(title: "配置飞书通知与云文档归档（可选）", isExpanded: $showFeishuSetup)
                if showFeishuSetup {
                    VStack(alignment: .leading, spacing: 10) {
                    Toggle(
                        "启用飞书推送",
                        isOn: Binding(
                            get: { viewModel.config.isPushProviderEnabled(.feishu) },
                            set: { viewModel.config.setPushProvider(.feishu, enabled: $0) }
                        )
                    )

                    Picker("接入模式", selection: $viewModel.config.feishu.mode) {
                        Text("群机器人 Webhook（10 秒免建应用）").tag(FeishuIntegrationMode.webhook)
                        Text("自建应用（云文档 + 卡片）").tag(FeishuIntegrationMode.selfBuiltApp)
                    }
                    .disabled(!viewModel.config.feishu.enabled)

                    if viewModel.config.feishu.mode == .webhook {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text("Webhook").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                TextField("https://open.feishu.cn/open-apis/bot/v2/hook/...", text: $viewModel.config.feishu.webhookURL)
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("签名密钥").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                SecureField("可选（未开启签名校验可留空）", text: $viewModel.feishuWebhookSecret)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        .disabled(!viewModel.config.feishu.enabled)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Button("打开飞书开放平台") {
                                    viewModel.openFeishuOpenPlatform()
                                }
                                .buttonStyle(.clerkSecondary)
                                .controlSize(.small)

                                Button("复制权限 JSON") {
                                    viewModel.copyFeishuPermissionsJSON()
                                }
                                .buttonStyle(.clerkSecondary)
                                .controlSize(.small)
                            }

                            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                                GridRow {
                                    Text("App ID").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                    TextField("cli_...", text: $viewModel.config.feishu.appID)
                                        .textFieldStyle(.roundedBorder)
                                }
                                GridRow {
                                    Text("App Secret").font(.caption).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                                    SecureField("输入 App Secret", text: $viewModel.feishuAppSecret)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            Text("进入主工作台后，可在「推送配置」设置中一键自动查找接收人并创建归档目录。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .disabled(!viewModel.config.feishu.enabled)
                    }

                    if viewModel.config.feishu.mode == .webhook {
                        HStack {
                            Button("发送测试卡片") {
                                Task {
                                    await viewModel.sendTestFeishuCard()
                                }
                            }
                            .buttonStyle(.clerkSecondary)
                            .disabled(viewModel.isTestingFeishu || !viewModel.config.feishu.enabled)

                            if viewModel.isTestingFeishu {
                                ProgressView().controlSize(.small)
                            } else if let result = viewModel.feishuTestResult {
                                Text(result)
                                    .font(.caption)
                                    .foregroundStyle(result.contains("成功") ? .green : .red)
                            }
                        }
                    }
                }
                    .padding(.top, 8)
                }
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            if currentStep != .permission {
                Button("上一步") {
                    if let prev = OnboardingStep(rawValue: currentStep.rawValue - 1) {
                        currentStep = prev
                    }
                }
                .buttonStyle(.clerkSecondary)
            }

            Spacer()

            switch currentStep {
            case .permission:
                if !canAdvanceFromPermission {
                    Text("请先授予完全磁盘访问权限")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("下一步") {
                    currentStep = .models
                }
                .buttonStyle(.clerkPrimary)
                .disabled(!canAdvanceFromPermission)

            case .models:
                if !canAdvanceFromModels {
                    Text("请先完成 2 个必需本地模型的准备")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("下一步") {
                    currentStep = .optionalSetup
                }
                .buttonStyle(.clerkPrimary)
                .disabled(!canAdvanceFromModels)

            case .optionalSetup:
                Button("暂不配置，仅本地模式进入") {
                    Task { await viewModel.completeOnboarding(localOnly: true) }
                }
                .buttonStyle(.clerkSecondary)

                Button("完成并开始使用") {
                    Task { await viewModel.completeOnboarding(localOnly: !viewModel.isAISummaryEnabled) }
                }
                .buttonStyle(.clerkPrimary)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }
}
