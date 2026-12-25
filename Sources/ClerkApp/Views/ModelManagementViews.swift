import AppKit
import ClerkCore
import ClerkWorkerKit
import SwiftUI

struct ModelMirrorPickerView: View {
    @Bindable var viewModel: AppViewModel
    @FocusState private var isCustomMirrorFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("下载镜像源", selection: $viewModel.config.modelMirror) {
                Text("ModelScope 魔搭社区（国内高速，推荐）").tag(ModelMirrorPreset.modelScope)
                Text("HF-Mirror 镜像").tag(ModelMirrorPreset.hfMirror)
                Text("Hugging Face 官方").tag(ModelMirrorPreset.huggingFace)
                Text("自定义镜像").tag(ModelMirrorPreset.custom)
            }
            .onChange(of: viewModel.config.modelMirror) { _, _ in
                viewModel.autoSaveNow()
            }

            if viewModel.config.modelMirror == .custom {
                TextField("自定义镜像 Base URL（如 https://www.modelscope.cn 或 https://hf-mirror.com）", text: $viewModel.config.customModelMirrorURL)
                    .textFieldStyle(.roundedBorder)
                    .focused($isCustomMirrorFocused)
                    .onSubmit {
                        viewModel.autoSaveNow()
                    }
                    .onChange(of: isCustomMirrorFocused) { oldValue, newValue in
                        if oldValue && !newValue {
                            viewModel.autoSaveNow()
                        }
                    }
            }

            Text("当前源不可用时会自动切换到备用源继续下载（支持断点续传）。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct DetectedLocalCachesBannerView: View {
    @Bindable var viewModel: AppViewModel

    private var detectedItems: [DetectedLocalModelCache] {
        ModelManager.userManagedSpecs.compactMap { viewModel.detectedLocalModelCaches[$0.id] }
    }

    private var sourceNames: String {
        var names: [String] = []
        for item in detectedItems where !names.contains(item.sourceLabel) {
            names.append(item.sourceLabel)
        }
        return names.joined(separator: "、")
    }

    var body: some View {
        if !detectedItems.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.checkmark")
                    .foregroundStyle(.blue)
                    .font(.title3)

                Text("检测到本机已有 \(detectedItems.count) 个模型缓存（\(sourceNames)），可直接导入免重复下载")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                Button {
                    Task { await viewModel.importAllDetectedLocalCaches() }
                } label: {
                    if viewModel.isImportingDetectedModels {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在导入…")
                        }
                    } else {
                        Text("一键导入缓存")
                    }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)
                .disabled(viewModel.isImportingDetectedModels || viewModel.isDownloadingModels)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor.opacity(0.2), lineWidth: 1)
            )
        }
    }
}

struct BuiltInDiarizerStatusRow: View {
    @Bindable var viewModel: AppViewModel

    private var isReady: Bool {
        viewModel.modelStatus.models["speech-swift-diarizer"] == true
            && viewModel.modelStatus.models["argmax-speakerkit"] == true
    }

    var body: some View {
        if isReady {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 2) {
                    Text("说话人分离模型（speech-swift + Argmax）")
                        .font(.subheadline)
                    Text("随应用内置：自动判断人数并生成平滑说话人时间轴（无需下载）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("随包内置")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.15), in: Capsule())
                    .foregroundStyle(.green)
            }
            .padding(.vertical, 2)
        } else {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("说话人分离模型（speech-swift + Argmax）")
                        .font(.subheadline)
                    Text("内置模型不完整，请使用包含模型的 Clerk.app 构建")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("未就绪")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
            .padding(.vertical, 2)
        }
    }
}

struct ModelRowView: View {
    @Bindable var viewModel: AppViewModel
    let spec: ModelArtifactSpec

    private var source: String {
        viewModel.modelStatus.modelSources[spec.id] ?? (viewModel.modelStatus.models[spec.id] == true ? "user_support" : "missing")
    }

    private var isDownloading: Bool {
        viewModel.isDownloadingModel(spec.id)
    }

    private var roleDescription: String {
        let sizeText = RecordingDisplay.formatBytes(spec.expectedSizeBytes)
        let role: String
        switch spec.id {
        case "qwen3-asr-1.7b-8bit":
            role = "核心语音识别模型（必需）"
        case "qwen3-forced-aligner-0.6b-8bit":
            role = "字词级时间戳对齐模型（必需）"
        default:
            role = "本地推理模型"
        }
        return sizeText.isEmpty ? role : "\(role) · \(sizeText)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(spec.name)
                        .font(.subheadline)
                        .lineLimit(1)
                    if isDownloading, let activeSource = viewModel.modelDownloadSource[spec.id], !activeSource.isEmpty {
                        Text("\(roleDescription) · 正在从 \(activeSource) 下载")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(roleDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if source == "missing",
                       !isDownloading,
                       let detected = viewModel.detectedLocalModelCaches[spec.id] {
                        Text("已检测到 \(detected.sourceLabel)（\(RecordingDisplay.formatBytes(detected.sizeBytes))）")
                            .font(.caption2)
                            .foregroundStyle(.blue)
                            .help(detected.directoryURL.path)
                    }
                }

                Spacer()

                if isDownloading {
                    downloadingControls
                } else {
                    statusAndActions
                }
            }

            if let errorMessage = viewModel.modelErrors[spec.id], !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    private var iconName: String {
        switch source {
        case "bundled", "user_support":
            return "checkmark.circle.fill"
        default:
            return "arrow.down.circle"
        }
    }

    private var iconColor: Color {
        switch source {
        case "bundled", "user_support":
            return .green
        default:
            return .secondary
        }
    }

    @ViewBuilder
    private var downloadingControls: some View {
        let progress = viewModel.modelDownloadProgress[spec.id] ?? 0
        let speed = viewModel.modelDownloadSpeed[spec.id] ?? 0
        let percent = Int((min(max(progress, 0), 1) * 100).rounded())
        let speedText = RecordingDisplay.formatSpeed(speed)

        HStack(spacing: 8) {
            ProgressView(value: min(max(progress, 0), 1))
                .frame(width: 90)

            Text(speedText.isEmpty ? "\(percent)%" : "\(percent)% · \(speedText)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button("取消") {
                viewModel.cancelDownload(modelID: spec.id)
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private var statusAndActions: some View {
        switch source {
        case "bundled":
            Text("随包内置")
                .font(.caption.bold())
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.green.opacity(0.15), in: Capsule())
                .foregroundStyle(.green)

        case "user_support":
            HStack(spacing: 6) {
                Text("本地已就绪")
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.15), in: Capsule())
                    .foregroundStyle(.green)

                Menu {
                    Button("重新下载") {
                        Task { await viewModel.downloadModel(spec) }
                    }
                    Button("重新离线导入…") {
                        chooseAndImportModel()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .clerkSubtleHoverIcon()
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
                .help("修复或替换本地模型")
            }

        default:
            if viewModel.detectedLocalModelCaches[spec.id] != nil {
                HStack(spacing: 6) {
                    Button("一键导入") {
                        Task { await viewModel.importDetectedLocalCache(for: spec) }
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                    .disabled(viewModel.isImportingDetectedModels)

                    Button("下载") {
                        Task { await viewModel.downloadModel(spec) }
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                    .disabled(viewModel.isImportingDetectedModels)

                    Button("手动选择…") {
                        chooseAndImportModel()
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                    .disabled(viewModel.isImportingDetectedModels)
                }
            } else {
                HStack(spacing: 6) {
                    Button("下载") {
                        Task { await viewModel.downloadModel(spec) }
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)

                    Button("离线导入…") {
                        chooseAndImportModel()
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }
            }
        }
    }

    private func chooseAndImportModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "选择 \(spec.name) 的模型文件或模型目录"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await viewModel.importModel(spec: spec, from: url)
            }
        }
    }
}
