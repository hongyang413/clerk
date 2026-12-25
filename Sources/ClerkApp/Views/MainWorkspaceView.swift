import AppKit
import ClerkCore
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: viewModel.selectedSection) { oldSection, newSection in
            guard oldSection != newSection, oldSection != .recordings else { return }
            NSApp.keyWindow?.makeFirstResponder(nil)
            Task { await viewModel.flushAutoSave() }
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sidebarNavButton(for: .recordings)

                Text("设置")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                ForEach([
                    MainSection.general,
                    MainSection.modelsAudio,
                    MainSection.remoteAI,
                    MainSection.push,
                ]) { section in
                    sidebarNavButton(for: section)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 250)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarStatusCard
        }
    }

    private func sidebarNavButton(for section: MainSection) -> some View {
        let isSelected = viewModel.selectedSection == section
        return Button {
            viewModel.selectedSection = section
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.sfSymbolName)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)

                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)

                Spacer()

                if section == .recordings, viewModel.attentionRecordingCount > 0 {
                    Text("\(viewModel.attentionRecordingCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.clerkSidebarNav(isSelected: isSelected))
    }

    private var sidebarStatusCard: some View {
        VStack(spacing: 0) {
            Divider()

            VStack(alignment: .leading, spacing: 8) {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                            .frame(width: 13)

                        Text("录音监听")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        statusPill(title: listeningStatusBadgeTitle, color: statusColor)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .help(listeningStatusHelp)

                    Button {
                        viewModel.selectedSection = .remoteAI
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(aiStatusColor)
                                .frame(width: 13)

                            Text("AI 总结")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            statusPill(title: aiStatusBadgeTitle, color: aiStatusColor)
                        }
                    }
                    .buttonStyle(SidebarStatusLinkButtonStyle())
                    .help(aiStatusHelp)

                    Button {
                        viewModel.selectedSection = .push
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(pushStatusColor)
                                .frame(width: 13)

                            Text("推送配置")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            statusPill(title: pushStatusBadgeTitle, color: pushStatusColor)
                        }
                    }
                    .buttonStyle(SidebarStatusLinkButtonStyle())
                    .help(pushStatusHelp)
                }

                Divider()
                    .opacity(0.6)

                HStack(spacing: 6) {
                    Button {
                        Task { await viewModel.togglePauseWatching() }
                    } label: {
                        Label(
                            viewModel.isPaused ? "恢复监听" : "暂停监听",
                            systemImage: viewModel.isPaused ? "play.fill" : "pause.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                    .disabled(!viewModel.hasFullDiskAccess)

                    Button {
                        Task { await viewModel.manualRescan() }
                    } label: {
                        if viewModel.isRescanning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.clerkSecondary(isIconOnly: true))
                    .controlSize(.small)
                    .help("立即扫描语音备忘录")
                    .disabled(!viewModel.hasFullDiskAccess || viewModel.isRescanning)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.05) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                        lineWidth: 0.75
                    )
            )
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .background(.ultraThinMaterial)
    }

    private func statusPill(title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private var listeningStatusBadgeTitle: String {
        switch viewModel.appStatus {
        case .idle: return "监听中"
        case .paused: return "已暂停"
        case .processing: return "处理中"
        case .permissionRequired: return "需授权"
        case .error: return "异常"
        }
    }

    private var listeningStatusHelp: String {
        switch viewModel.appStatus {
        case .idle: return "正在监听 Apple 语音备忘录同步目录"
        case .paused: return "自动监听已暂停，点击下方「恢复监听」重新开启"
        case .processing: return "正在转写或整理新录音"
        case .permissionRequired: return "需要完全磁盘访问权限才能读取语音备忘录"
        case let .error(message): return message
        }
    }

    private var aiStatusBadgeTitle: String {
        if viewModel.isAISummaryEnabled {
            return "已开启"
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return "已关闭"
        }
        return "未配置"
    }

    private var aiStatusColor: Color {
        if viewModel.isAISummaryEnabled {
            return .green
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return .secondary
        }
        return .orange
    }

    private var aiStatusHelp: String {
        if viewModel.isAISummaryEnabled {
            return "\(viewModel.config.ai.provider.displayName) · \(viewModel.config.ai.model)（点击前往 AI 总结配置）"
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return "AI 总结已关闭，点击前往开启"
        }
        return "尚未完成 AI 模型配置，点击前往配置"
    }

    private var isActivePushConfigured: Bool {
        guard viewModel.config.activePushProvider == .feishu else { return false }
        switch viewModel.config.feishu.mode {
        case .webhook:
            return !viewModel.config.feishu.webhookURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .selfBuiltApp:
            return !viewModel.config.feishu.appID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !viewModel.feishuAppSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var pushStatusBadgeTitle: String {
        if let provider = viewModel.config.activePushProvider {
            return isActivePushConfigured ? provider.displayName : "待配置"
        }
        return "未开启"
    }

    private var pushStatusColor: Color {
        if viewModel.config.activePushProvider != nil {
            return isActivePushConfigured ? .green : .orange
        }
        return .secondary
    }

    private var pushStatusHelp: String {
        if let provider = viewModel.config.activePushProvider {
            if isActivePushConfigured {
                let modeLabel = viewModel.config.feishu.mode == .webhook ? "群机器人 Webhook" : "自建应用"
                return "\(provider.displayName)推送已开启（\(modeLabel)），点击前往推送配置"
            }
            return "已启用\(provider.displayName)推送，但凭证尚未填写完整，点击前往配置"
        }
        return "尚未开启外部推送，点击前往配置"
    }

    private var statusColor: Color {
        switch viewModel.appStatus {
        case .idle: return .green
        case .paused: return .secondary
        case .processing: return .accentColor
        case .permissionRequired: return .orange
        case .error: return .red
        }
    }

    private var detailContent: some View {
        VStack(spacing: 0) {
            if let error = viewModel.lastError, !error.isEmpty {
                globalErrorBanner(error)
                Divider()
            }

            Group {
                switch viewModel.selectedSection {
                case .recordings:
                    RecordingsView(viewModel: viewModel)
                case .general:
                    GeneralSettingsView(viewModel: viewModel)
                case .modelsAudio:
                    ModelsAudioSettingsView(viewModel: viewModel)
                case .remoteAI:
                    RemoteAISettingsView(viewModel: viewModel)
                case .push:
                    PushSettingsView(viewModel: viewModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(viewModel.selectedSection.title)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                if viewModel.selectedSection != .recordings {
                    saveStatusBadge
                }
            }
        }
    }

    @ViewBuilder
    private var saveStatusBadge: some View {
        if case let .failed(reason) = viewModel.saveStatus {
            Label("保存失败: \(reason)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        } else {
            EmptyView()
        }
    }

    private func globalErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer()
            Button("复制") {
                viewModel.copyToClipboard(message)
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.mini)
            Button("关闭") {
                viewModel.dismissError()
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.mini)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
    }
}

private struct SidebarStatusLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SidebarStatusLinkButtonBody(configuration: configuration)
    }
}

private struct SidebarStatusLinkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(
                shape.fill(
                    configuration.isPressed
                        ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                        : (isHovered ? Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055) : Color.clear)
                )
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .pointingHandCursor()
    }
}
