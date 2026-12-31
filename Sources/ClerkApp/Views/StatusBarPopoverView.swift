import ClerkCore
import SwiftUI

struct StatusBarPopoverView: View {
    @Bindable var viewModel: AppViewModel
    let onOpenMainWindow: () -> Void
    let onClosePopover: () -> Void
    let onQuit: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var statusColor: Color {
        switch viewModel.appStatus {
        case .idle: return .green
        case .paused: return .secondary
        case .processing: return .accentColor
        case .permissionRequired: return .orange
        case .voiceMemosDirectoryMissing: return .orange
        case .error: return .red
        }
    }

    private var recentItems: [RecordingRecord] {
        let preferred = viewModel.allRecordings.filter { record in
            record.status == .done
                || RecordingDisplay.isInProgress(record.status)
                || record.status == .failed
        }
        return Array(preferred.sorted { $0.recordedAt > $1.recordedAt }.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            statusHeader
                .padding(12)

            Divider()

            quickActionsRow
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            Divider()

            recentRecordingsSection
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

            Divider()

            footerBar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .frame(width: ClerkDesign.Window.statusPopoverWidth)
    }

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)

                if let notice = viewModel.popoverStatusNotice, viewModel.activeProgress == nil {
                    Text(notice)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                } else if let progress = viewModel.activeProgress {
                    let pct = Int((min(max(progress.stageProgress, 0), 1) * 100).rounded())
                    Text(RecordingDisplay.stageLabel(for: progress.status))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(pct)%")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                } else {
                    Text(viewModel.appStatus.label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                }
            }

            if !viewModel.hasFullDiskAccess {
                HStack(spacing: 8) {
                    Button("打开系统设置") {
                        viewModel.openFullDiskAccessSettings()
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.mini)

                    Button("重新检查") {
                        Task { await viewModel.refreshPermissions() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.mini)

                    Spacer()
                }
            } else if viewModel.isWaitingForVoiceMemosDirectory {
                HStack(spacing: 8) {
                    Button("打开语音备忘录") {
                        viewModel.openVoiceMemosApp()
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.mini)

                    Button("重新检查") {
                        Task { await viewModel.refreshPermissions() }
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.mini)

                    Spacer()
                }
            }

            if let progress = viewModel.activeProgress {
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        ProgressView(value: min(max(progress.stageProgress, 0), 1))
                            .progressViewStyle(.linear)

                        if PipelineCoordinator.isCancellableStage(progress.status) {
                            Button {
                                Task { await viewModel.cancelRecording(id: progress.recordingID) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("取消当前处理")
                        }
                    }
                }
            }
        }
    }

    private var quickActionsRow: some View {
        HStack(spacing: 8) {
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

            Button {
                Task { await viewModel.manualRescan() }
            } label: {
                HStack(spacing: 5) {
                    if viewModel.isRescanning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text("立即扫描")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)
            .disabled(!viewModel.hasFullDiskAccess || viewModel.isRescanning)
        }
    }

    private var recentRecordingsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近录音")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if recentItems.isEmpty {
                Text("暂无已处理或进行中的录音")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 2) {
                    ForEach(recentItems) { record in
                        recentRow(record)
                    }
                }
            }
        }
    }

    private func recentRow(_ record: RecordingRecord) -> some View {
        let title = displayTitle(for: record)
        let rowColor = RecordingDisplay.statusColor(for: record.status)
        let hasFailedDelivery = viewModel.hasFailedDelivery(for: record.id)
        let dotColor: Color = (record.status == .failed || hasFailedDelivery) ? .red : rowColor

        return Button {
            handleOpenRecording(record)
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(ClerkDesign.Typography.statusPopoverTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(RecordingDisplay.formatDate(record.recordedAt))
                            .monospacedDigit()
                        Text("·")
                        if RecordingDisplay.isInProgress(record.status) {
                            Text(RecordingDisplay.stageLabel(for: record.status))
                                .foregroundStyle(Color.accentColor)
                        } else if record.status == .failed || hasFailedDelivery {
                            Text("失败")
                                .foregroundStyle(.red)
                        } else {
                            Text(RecordingDisplay.formatDuration(record.durationSeconds))
                                .monospacedDigit()
                        }
                    }
                    .font(ClerkDesign.Typography.statusPopoverMeta)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(PopoverRowButtonStyle())
    }

    private var footerBar: some View {
        HStack {
            Button("打开主窗口") {
                onClosePopover()
                onOpenMainWindow()
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)

            Spacer()

            Button {
                onClosePopover()
                onQuit()
            } label: {
                Text("退出 Clerk")
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.clerkSubtleIcon)
        }
    }

    private func displayTitle(for record: RecordingRecord) -> String {
        if let summary = record.summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        return record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
    }

    private func handleOpenRecording(_ record: RecordingRecord) {
        onClosePopover()
        if viewModel.summaryMarkdownPath(for: record) != nil {
            viewModel.previewRecording(record, preferredTab: .summary)
        } else if viewModel.dialogueMarkdownPath(for: record) != nil {
            viewModel.previewRecording(record, preferredTab: .dialogue)
        } else {
            viewModel.selectedSection = .recordings
            onOpenMainWindow()
        }
    }
}

private struct PopoverRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PopoverRowButtonBody(configuration: configuration)
    }
}

private struct PopoverRowButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .background(
                shape.fill(
                    configuration.isPressed
                        ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                        : (isHovered ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05) : Color.clear)
                )
            )
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}
