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
                    .font(ClerkDesign.Typography.helperTextMedium)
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
        .navigationSplitViewColumnWidth(
            min: ClerkDesign.Window.sidebarMin,
            ideal: ClerkDesign.Window.sidebarIdeal,
            max: ClerkDesign.Window.sidebarMax
        )
        .background(ClerkDesign.Surface.sidebarBackground(for: colorScheme).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarStatusCard
        }
    }

    private func sidebarNavButton(for section: MainSection) -> some View {
        let isSelected = viewModel.selectedSection == section
        let showBadge = section == .recordings && viewModel.attentionRecordingCount > 0
        let hasFailures = viewModel.hasAttentionFailures
        let badgeColor: Color = hasFailures ? .red : .accentColor

        return Button {
            viewModel.selectedSection = section
        } label: {
            HStack(spacing: 8) {
                Image(systemName: section.sfSymbolName)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 18)

                Text(section.title)
                    .font(isSelected ? ClerkDesign.Typography.sidebarItemSelected : ClerkDesign.Typography.sidebarItem)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Spacer()

                if showBadge && !hasFailures {
                    Text("\(viewModel.attentionRecordingCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
            }
        }
        .buttonStyle(.clerkSidebarNav(isSelected: isSelected))
        .overlay(alignment: .trailing) {
            if showBadge && hasFailures {
                Button {
                    viewModel.openFailedRecordingsFilter()
                } label: {
                    Text("\(viewModel.attentionRecordingCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
                .help("查看失败录音")
            }
        }
    }

    private var sidebarStatusCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(ClerkDesign.Surface.splitDivider(for: colorScheme))
                .frame(height: 0.75)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                            .frame(width: 13)

                        Text("语音备忘录")
                            .font(ClerkDesign.Typography.sidebarStatusLabel)
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        statusPill(title: listeningStatusBadgeTitle, color: statusColor)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .help(listeningStatusHelp)

                    Button {
                        viewModel.selectedSection = .remoteAI
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(aiStatusColor)
                                .frame(width: 13)

                            Text("AI 纪要")
                                .font(ClerkDesign.Typography.sidebarStatusLabel)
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
                                .font(ClerkDesign.Typography.sidebarStatusLabel)
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            statusPill(title: pushStatusBadgeTitle, color: pushStatusColor)
                        }
                    }
                    .buttonStyle(SidebarStatusLinkButtonStyle())
                    .help(pushStatusHelp)
                }

                Button {
                    Task { await viewModel.togglePauseWatching() }
                } label: {
                    Label(
                        viewModel.isPaused ? "恢复同步" : "暂停同步",
                        systemImage: viewModel.isPaused ? "play.fill" : "pause.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.clerkSecondary)
                .controlSize(.small)
                .disabled(!viewModel.hasFullDiskAccess)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
    }

    private func statusPill(title: String, color: Color) -> some View {
        Text(title)
            .font(ClerkDesign.Typography.sidebarStatusPill)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private var listeningStatusBadgeTitle: String {
        switch viewModel.voiceMemosSyncStatus {
        case .idle: return "自动同步"
        case .paused: return "已暂停"
        case .processing: return "处理中"
        case .permissionRequired: return "需授权"
        case .directoryNotInitialized: return "待初始化"
        case .error: return "异常"
        }
    }

    private var listeningStatusHelp: String {
        switch viewModel.voiceMemosSyncStatus {
        case .idle: return "正在自动发现 Apple 语音备忘录的新录音"
        case .paused: return "语音备忘录自动同步已暂停，点击下方「恢复同步」重新开启"
        case .processing: return "正在转写或整理新录音"
        case .permissionRequired: return "需要完全磁盘访问权限才能读取语音备忘录"
        case .directoryNotInitialized: return "尚未检测到本机「语音备忘录」目录，请先打开「语音备忘录」或开启 iCloud 同步"
        case let .error(message): return message
        }
    }

    private var aiStatusBadgeTitle: String {
        if let aiErr = viewModel.aiRuntimeError, !aiErr.isEmpty {
            return "异常"
        }
        if viewModel.isAISummaryEnabled {
            return "已开启"
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return "已关闭"
        }
        return "未配置"
    }

    private var aiStatusColor: Color {
        if let aiErr = viewModel.aiRuntimeError, !aiErr.isEmpty {
            return .red
        }
        if viewModel.isAISummaryEnabled {
            return .green
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return .secondary
        }
        return .orange
    }

    private var aiStatusHelp: String {
        if let aiErr = viewModel.aiRuntimeError, !aiErr.isEmpty {
            return "\(aiErr)（点击前往 AI 纪要配置）"
        }
        if viewModel.isAISummaryEnabled {
            return "\(viewModel.activeAIStatusDescription)（点击前往 AI 纪要配置）"
        }
        if viewModel.isAIConnectionVerified && viewModel.config.localOnlyMode {
            return "AI 纪要已关闭，点击前往开启"
        }
        return "尚未完成 AI 模型配置，点击前往配置"
    }

    private var enabledPushProviders: [PushProvider] {
        viewModel.config.enabledPushProviders
    }

    private var unconfiguredEnabledPushProviders: [PushProvider] {
        enabledPushProviders.filter { !viewModel.isPushProviderConfigured($0) }
    }

    private var pushStatusBadgeTitle: String {
        if let pushErr = viewModel.pushRuntimeError, !pushErr.isEmpty {
            return "异常"
        }
        let enabled = enabledPushProviders
        guard !enabled.isEmpty else { return "未开启" }
        if !unconfiguredEnabledPushProviders.isEmpty {
            return "待配置"
        }
        if enabled.count == 1, let sole = enabled.first {
            return sole.displayName
        }
        return "已开启 \(enabled.count) 项"
    }

    private var pushStatusColor: Color {
        if let pushErr = viewModel.pushRuntimeError, !pushErr.isEmpty {
            return .red
        }
        guard !enabledPushProviders.isEmpty else { return .secondary }
        return unconfiguredEnabledPushProviders.isEmpty ? .green : .orange
    }

    private var pushStatusHelp: String {
        if let pushErr = viewModel.pushRuntimeError, !pushErr.isEmpty {
            return "\(pushErr)（点击前往推送配置）"
        }
        let enabled = enabledPushProviders
        guard !enabled.isEmpty else {
            return "尚未开启外部推送，点击前往配置"
        }
        let missing = unconfiguredEnabledPushProviders
        if !missing.isEmpty {
            let names = missing.map(\.displayName).joined(separator: "、")
            return "\(names)尚未完成配置，点击前往推送配置"
        }
        let names = enabled.map(\.displayName).joined(separator: "、")
        return "已开启推送渠道：\(names)（点击前往推送配置）"
    }

    private var statusColor: Color {
        switch viewModel.voiceMemosSyncStatus {
        case .idle: return .green
        case .paused: return .secondary
        case .processing: return .accentColor
        case .permissionRequired: return .orange
        case .directoryNotInitialized: return .orange
        case .error: return .red
        }
    }

    private var windowTitleLabel: some View {
        HStack(spacing: 6) {
            Text("Clerk")
                .font(ClerkDesign.Typography.windowTitlePrefix)
                .foregroundStyle(.secondary)
            Text("·")
                .font(ClerkDesign.Typography.windowTitle)
                .foregroundStyle(.tertiary)
            Text(viewModel.selectedSection.title)
                .font(ClerkDesign.Typography.windowTitle)
                .foregroundStyle(.primary)
        }
        .lineLimit(1)
    }

    @ToolbarContentBuilder
    private var principalTitleToolbarItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                windowTitleLabel
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                windowTitleLabel
            }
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
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(ClerkDesign.Surface.splitDivider(for: colorScheme))
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .navigationTitle("")
        .toolbar {
            principalTitleToolbarItem

            if viewModel.selectedSection != .recordings,
               case let .failed(reason) = viewModel.saveStatus {
                ToolbarItem(placement: .automatic) {
                    Label("保存失败: \(reason)", systemImage: "exclamationmark.triangle.fill")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(.red)
                }
            }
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
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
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
    }
}
