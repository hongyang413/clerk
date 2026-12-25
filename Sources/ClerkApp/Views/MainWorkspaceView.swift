import ClerkCore
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var sidebar: some View {
        List(selection: $viewModel.selectedSection) {
            Section {
                Label {
                    HStack {
                        Text(MainSection.recordings.title)
                        Spacer()
                        if viewModel.attentionRecordingCount > 0 {
                            Text("\(viewModel.attentionRecordingCount)")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                } icon: {
                    Image(systemName: MainSection.recordings.sfSymbolName)
                }
                .tag(MainSection.recordings)
            }

            Section("设置") {
                ForEach([
                    MainSection.general,
                    MainSection.modelsAudio,
                    MainSection.remoteAI,
                    MainSection.push,
                ]) { section in
                    Label(section.title, systemImage: section.sfSymbolName)
                        .tag(section)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 250)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarStatusCard
        }
    }

    private var sidebarStatusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()

            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.appStatus.label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(viewModel.effectiveAIModeLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                Button {
                    Task { await viewModel.togglePauseWatching() }
                } label: {
                    Label(
                        viewModel.isPaused ? "恢复" : "暂停",
                        systemImage: viewModel.isPaused ? "play.fill" : "pause.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .disabled(!viewModel.hasFullDiskAccess)

                Button {
                    Task { await viewModel.manualRescan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("立即扫描语音备忘录")
                .disabled(!viewModel.hasFullDiskAccess)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .padding(.top, 4)
        .background(.ultraThinMaterial)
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
        switch viewModel.saveStatus {
        case .idle:
            EmptyView()
        case .saving:
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("保存中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .saved:
            Label("已保存", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case let .failed(reason):
            Label("保存失败: \(reason)", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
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
            .controlSize(.mini)
            Button("关闭") {
                viewModel.dismissError()
            }
            .controlSize(.mini)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
    }
}
