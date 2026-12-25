import ClerkCore
import ClerkMacPlatform
import SwiftUI

struct RecordingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var searchText: String = ""
    @State private var filter: RecordingFilter = .daily
    @State private var expandedErrorIDs: Set<String> = []
    @State private var pendingReprocessRecord: RecordingRecord?
    @State private var isBatchMode: Bool = false
    @State private var selectedRecordIDs: Set<String> = []
    @State private var pendingDeleteRequest: DeleteConfirmationRequest?

    enum RecordingFilter: String, CaseIterable, Identifiable {
        case daily = "日常记录"
        case raw = "原始录音"
        case failed = "失败"

        var id: String { rawValue }
    }

    private struct DeleteConfirmationRequest: Identifiable {
        let id = UUID()
        let ids: [String]
        let mode: RecordingDeletionMode
        let singleTitle: String?
    }

    private var deletionModeForCurrentFilter: RecordingDeletionMode {
        filter == .raw ? .hideFromLibrary : .resetToRawUnprocessed
    }

    private var filteredRecordings: [RecordingRecord] {
        viewModel.allRecordings.filter { record in
            switch filter {
            case .daily:
                if record.status != .done && !RecordingDisplay.isInProgress(record.status) {
                    return false
                }
            case .raw:
                break
            case .failed:
                let hasFailedDelivery = viewModel.hasFailedDelivery(for: record.id)
                if record.status != .failed && !hasFailedDelivery { return false }
            }

            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return true }
            let name = record.title ?? URL(fileURLWithPath: record.sourcePath).lastPathComponent
            let summary = record.summaryTitle ?? ""
            return name.localizedCaseInsensitiveContains(query)
                || summary.localizedCaseInsensitiveContains(query)
                || record.sourcePath.localizedCaseInsensitiveContains(query)
        }
    }

    private var selectableIDsInCurrentFilter: [String] {
        filteredRecordings
            .filter { !RecordingDisplay.isInProgress($0.status) }
            .map(\.id)
    }

    private var selectedIDsInCurrentFilter: [String] {
        selectableIDsInCurrentFilter.filter { selectedRecordIDs.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let progress = viewModel.activeProgress {
                activeJobBanner(progress)
                Divider()
            }

            toolbar
            Divider()

            if !viewModel.pendingCloudRecordings.isEmpty {
                cloudPendingBanner(viewModel.pendingCloudRecordings)
                Divider()
            } else if let feedback = viewModel.lastScanFeedback, !feedback.isEmpty {
                scanFeedbackBanner(feedback)
                Divider()
            }

            if isBatchMode {
                batchActionBar
                Divider()
            }

            if filter == .raw && viewModel.hiddenRecordingCount > 0 {
                hiddenRecordingsBanner
                Divider()
            }

            if filteredRecordings.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredRecordings) { record in
                            recordingRowCard(record)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .task {
            await viewModel.refreshRecordings()
        }
        .onChange(of: filter) { _, _ in
            selectedRecordIDs.removeAll()
        }
        .onChange(of: isBatchMode) { _, newValue in
            if !newValue {
                selectedRecordIDs.removeAll()
            }
        }
        .confirmationDialog(
            "确认重新处理这条录音？",
            isPresented: Binding(
                get: { pendingReprocessRecord != nil },
                set: { if !$0 { pendingReprocessRecord = nil } }
            ),
            presenting: pendingReprocessRecord
        ) { record in
            Button("重新处理", role: .destructive) {
                Task { await viewModel.reprocessRecording(id: record.id, forceFresh: true) }
            }
            Button("取消", role: .cancel) {}
        } message: { record in
            let title = displayTitle(for: record, in: filter)
            Text("将重新执行「\(title)」的整理与归档流程（若启用远端 AI 会再次消耗接口额度）。")
        }
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: Binding(
                get: { pendingDeleteRequest != nil },
                set: { if !$0 { pendingDeleteRequest = nil } }
            ),
            presenting: pendingDeleteRequest
        ) { request in
            Button("确认删除", role: .destructive) {
                Task {
                    await viewModel.deleteRecordings(ids: request.ids, mode: request.mode)
                    selectedRecordIDs.subtract(request.ids)
                    if selectedIDsInCurrentFilter.isEmpty {
                        isBatchMode = false
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            switch request.mode {
            case .resetToRawUnprocessed:
                Text("将从当前列表移除，并在「原始录音」中恢复为「未处理」状态；已生成的录音工作目录（含会议总结、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
            case .hideFromLibrary:
                Text("将从书记员所有列表中彻底隐藏，自动扫描不再拉取（可在「原始录音」中手动点击「重新拉取」恢复）；已生成的录音工作目录（含会议总结、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
            }
        }
    }

    private var deleteDialogTitle: String {
        guard let request = pendingDeleteRequest else { return "确认删除？" }
        if request.ids.count == 1, let title = request.singleTitle {
            return "确认删除「\(title)」？"
        }
        return "确认删除已选的 \(request.ids.count) 条录音？"
    }

    private func activeJobBanner(_ progress: PipelineProgressSnapshot) -> some View {
        let pct = Int((min(max(progress.stageProgress, 0), 1) * 100).rounded())
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "waveform.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(progress.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(RecordingDisplay.stageLabel(for: progress.status)) · \(pct)%")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .monospacedDigit()
            }
            ProgressView(value: min(max(progress.stageProgress, 0), 1))
                .progressViewStyle(.linear)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            TextField("搜索录音标题或路径…", text: $searchText)
                .textFieldStyle(.roundedBorder)

            ClerkSegmentedControl(
                selection: $filter,
                options: RecordingFilter.allCases,
                title: \.rawValue
            )

            Button {
                isBatchMode.toggle()
            } label: {
                Label(isBatchMode ? "完成" : "批量", systemImage: isBatchMode ? "checkmark.circle.fill" : "checklist")
            }
            .buttonStyle(.clerkSecondary(isActive: isBatchMode))
            .disabled(selectableIDsInCurrentFilter.isEmpty && !isBatchMode)
            .help(isBatchMode ? "退出批量操作" : "批量选择并删除录音")

            Button {
                viewModel.openArchiveDirectory()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.clerkSecondary(isIconOnly: true))
            .help("打开本地 Markdown 归档目录")

            Button {
                Task { await viewModel.manualRescan() }
            } label: {
                if viewModel.isRescanning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.clerkSecondary(isIconOnly: true))
            .disabled(viewModel.isRescanning)
            .help("扫描语音备忘录并刷新列表")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var batchActionBar: some View {
        let allSelectable = selectableIDsInCurrentFilter
        let selectedCount = selectedIDsInCurrentFilter.count
        let allSelected = !allSelectable.isEmpty && selectedCount == allSelectable.count

        return HStack(spacing: 10) {
            Button(allSelected ? "取消全选" : "全选") {
                if allSelected {
                    selectedRecordIDs.subtract(allSelectable)
                } else {
                    selectedRecordIDs.formUnion(allSelectable)
                }
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)
            .disabled(allSelectable.isEmpty)

            Text("已选 \(selectedCount) 项")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            Button("批量删除 (\(selectedCount))", role: .destructive) {
                let ids = selectedIDsInCurrentFilter
                guard !ids.isEmpty else { return }
                pendingDeleteRequest = DeleteConfirmationRequest(
                    ids: ids,
                    mode: deletionModeForCurrentFilter,
                    singleTitle: nil
                )
            }
            .buttonStyle(.clerkPrimary)
            .controlSize(.small)
            .disabled(selectedCount == 0)

            Button("完成") {
                isBatchMode = false
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.06))
    }

    private var hiddenRecordingsBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("已隐藏 \(viewModel.hiddenRecordingCount) 条原始录音（自动扫描不会恢复）")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("重新拉取") {
                Task { await viewModel.restoreHiddenAndRescan() }
            }
            .buttonStyle(.clerkSecondary)
            .controlSize(.small)
            .disabled(viewModel.isRescanning)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.06))
    }

    private func cloudPendingBanner(_ items: [CloudPendingRecording]) -> some View {
        let previewTitles = items.prefix(3).map { "「\($0.title)」" }.joined(separator: "、")
        let suffix = items.count > 3 ? " 等 \(items.count) 条" : ""
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.title3)
                .foregroundStyle(.orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text("发现 \(items.count) 条语音备忘录尚未下载到本机")
                    .font(.subheadline.weight(.semibold))
                Text("\(previewTitles)\(suffix) · iCloud 语音备忘录默认按需下载音频文件。请在 macOS「语音备忘录」中点击播放该录音以触发下载，下载完成后书记员会自动识别并处理。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button("打开语音备忘录") {
                    viewModel.openVoiceMemosApp()
                }
                .buttonStyle(.clerkSecondary)
                .controlSize(.small)

                Button("重新扫描") {
                    Task { await viewModel.manualRescan() }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)
                .disabled(viewModel.isRescanning)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
    }

    private func scanFeedbackBanner(_ feedback: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
            Text(feedback)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.green.opacity(0.06))
    }

    @ViewBuilder
    private var emptyStateView: some View {
        let queryEmpty = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if filter == .daily && queryEmpty {
            ContentUnavailableView {
                Label("暂无已转写录音", systemImage: "waveform")
            } description: {
                Text("当 iPhone / Apple Watch 语音备忘录同步到本机后，书记员会自动识别并生成纪要。")
            } actions: {
                if !viewModel.allRecordings.isEmpty {
                    Button("查看原始录音（\(viewModel.allRecordings.count) 条）") {
                        filter = .raw
                    }
                    .buttonStyle(.clerkPrimary)
                }
                Button("立即扫描") {
                    Task { await viewModel.manualRescan() }
                }
                .buttonStyle(.clerkSecondary)
            }
        } else if filter == .raw && queryEmpty {
            ContentUnavailableView {
                Label("暂无原始录音", systemImage: "waveform")
            } description: {
                if viewModel.hiddenRecordingCount > 0 {
                    Text("当前有 \(viewModel.hiddenRecordingCount) 条已隐藏的原始录音，可点击下方「重新拉取」恢复。")
                } else {
                    Text("点击「立即扫描」从 Apple 语音备忘录同步本地录音。")
                }
            } actions: {
                if viewModel.hiddenRecordingCount > 0 {
                    Button("重新拉取（\(viewModel.hiddenRecordingCount) 条已隐藏）") {
                        Task { await viewModel.restoreHiddenAndRescan() }
                    }
                    .buttonStyle(.clerkPrimary)
                }
                Button("立即扫描") {
                    Task { await viewModel.manualRescan() }
                }
                .buttonStyle(.clerkSecondary)
            }
        } else if filter == .failed && queryEmpty {
            ContentUnavailableView(
                "暂无失败录音",
                systemImage: "checkmark.circle",
                description: Text("所有待处理的录音均未出现失败记录。")
            )
        } else {
            ContentUnavailableView(
                "无匹配录音",
                systemImage: "waveform.slash",
                description: Text("尝试调整搜索关键词或切换状态筛选。")
            )
        }
    }

    private func originalTitle(for record: RecordingRecord) -> String {
        record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
    }

    private func displayTitle(for record: RecordingRecord, in currentFilter: RecordingFilter) -> String {
        let orig = originalTitle(for: record)
        if currentFilter != .raw,
           let summary = record.summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        return orig
    }

    private func recordingRowCard(_ record: RecordingRecord) -> some View {
        let origName = originalTitle(for: record)
        let trimmedSummary = record.summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctSummary = (trimmedSummary?.isEmpty == false) && (trimmedSummary != origName)
        let displayName = displayTitle(for: record, in: filter)
        let pushDocURL = viewModel.pushDocURL(for: record.id)
        let deliveries = viewModel.deliveries(for: record.id)
        let hasFailedDelivery = deliveries.contains(where: { $0.status == .failed })
        let isRunning = RecordingDisplay.isInProgress(record.status)
        let activeSnapshot = viewModel.activeProgress?.recordingID == record.id ? viewModel.activeProgress : nil
        let combinedError = resolvedErrorMessage(record: record, deliveries: deliveries)
        let isSelected = isBatchMode && selectedRecordIDs.contains(record.id)

        let badge: (label: String, color: Color) = filter == .raw
            ? RecordingDisplay.rawTabBadge(for: record.status)
            : (RecordingDisplay.stageLabel(for: record.status), RecordingDisplay.statusColor(for: record.status))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if isBatchMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isRunning ? Color.secondary.opacity(0.35) : (isSelected ? Color.accentColor : Color.secondary))
                        .padding(.top, 2)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(displayName)
                            .font(.headline)
                            .lineLimit(1)

                        Text(badge.label)
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.14), in: Capsule())
                            .foregroundStyle(badge.color)
                    }

                    HStack(spacing: 10) {
                        Label(RecordingDisplay.formatDate(record.recordedAt), systemImage: "calendar")
                        Label(RecordingDisplay.formatDuration(record.durationSeconds), systemImage: "clock")
                        if hasDistinctSummary {
                            if filter == .raw, let trimmedSummary {
                                Text("纪要：\(trimmedSummary)")
                                    .lineLimit(1)
                            } else if filter != .raw {
                                Text("原录音：\(origName)")
                                    .lineLimit(1)
                            }
                        }
                        if record.attemptCount > 1 {
                            Text("尝试 \(record.attemptCount) 次")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    if !deliveries.isEmpty {
                        deliveryBadges(deliveries)
                    }
                }

                Spacer()

                if !isBatchMode {
                    rowActions(
                        record: record,
                        displayName: displayName,
                        pushDocURL: pushDocURL,
                        hasFailedDelivery: hasFailedDelivery,
                        isRunning: isRunning
                    )
                }
            }

            if let snapshot = activeSnapshot {
                ProgressView(value: min(max(snapshot.stageProgress, 0), 1))
                    .progressViewStyle(.linear)
            }

            if let combinedError, !combinedError.isEmpty {
                errorDetailBox(recordID: record.id, message: combinedError)
            }
        }
        .padding(12)
        .clerkSelectableCard(
            isInteractive: isBatchMode && !isRunning,
            isSelected: isSelected
        )
        .onTapGesture {
            guard isBatchMode, !isRunning else { return }
            if selectedRecordIDs.contains(record.id) {
                selectedRecordIDs.remove(record.id)
            } else {
                selectedRecordIDs.insert(record.id)
            }
        }
    }

    private func deliveryBadges(_ deliveries: [DeliveryRecord]) -> some View {
        HStack(spacing: 6) {
            ForEach(deliveries) { delivery in
                let label = RecordingDisplay.deliveryChannelLabel(delivery.channelID)
                let symbol = delivery.status == .success ? "checkmark" : (delivery.status == .failed ? "xmark" : "clock")
                let color: Color = delivery.status == .success ? .green : (delivery.status == .failed ? .red : .secondary)

                HStack(spacing: 3) {
                    Image(systemName: symbol)
                    Text(label)
                }
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color.opacity(0.12), in: Capsule())
                .foregroundStyle(color)
                .help(delivery.lastError ?? label)
            }
        }
    }

    private func errorDetailBox(recordID: String, message: String) -> some View {
        let isExpanded = expandedErrorIDs.contains(recordID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(isExpanded ? nil : 2)
                    .textSelection(.enabled)

                Spacer()

                Button(isExpanded ? "收起" : "详情") {
                    if isExpanded {
                        expandedErrorIDs.remove(recordID)
                    } else {
                        expandedErrorIDs.insert(recordID)
                    }
                }
                .buttonStyle(.clerkLink)
                .font(.caption2)

                Button("复制") {
                    viewModel.copyToClipboard(message)
                }
                .buttonStyle(.clerkLink)
                .font(.caption2)
            }
        }
        .padding(8)
        .background(Color.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func rowActions(
        record: RecordingRecord,
        displayName: String,
        pushDocURL: String?,
        hasFailedDelivery: Bool,
        isRunning: Bool
    ) -> some View {
        let workspaceURL = viewModel.workspaceDirectoryURL(for: record)
        let dialoguePath = viewModel.dialogueMarkdownPath(for: record)
        let summaryPath = viewModel.summaryMarkdownPath(for: record)
        let deleteHelp = filter == .raw ? "彻底隐藏并删除产物" : "删除"

        HStack(spacing: 6) {
            if isRunning {
                Text("处理中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if record.status == .failed || hasFailedDelivery {
                if let dialoguePath {
                    Button("查看对话") {
                        viewModel.openLocalMarkdown(path: dialoguePath)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }

                if let summaryPath {
                    Button("查看总结") {
                        viewModel.openLocalMarkdown(path: summaryPath)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }

                if let pushDocURL {
                    Button("查看推送文档") {
                        viewModel.openFeishuDoc(urlString: pushDocURL)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }

                Button("重试") {
                    Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)

                Button {
                    pendingReprocessRecord = record
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .help("重新处理")

                if workspaceURL != nil {
                    Button {
                        viewModel.openWorkspaceDirectory(for: record)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.clerkSecondary(isIconOnly: true))
                    .controlSize(.small)
                    .help("查看工作目录")
                }

                Button {
                    pendingDeleteRequest = DeleteConfirmationRequest(
                        ids: [record.id],
                        mode: deletionModeForCurrentFilter,
                        singleTitle: displayName
                    )
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true, isDestructive: true))
                .controlSize(.small)
                .help(deleteHelp)
            } else if record.status == .done {
                if let dialoguePath {
                    if summaryPath == nil && pushDocURL == nil {
                        Button("查看对话") {
                            viewModel.openLocalMarkdown(path: dialoguePath)
                        }
                        .buttonStyle(.clerkPrimary)
                        .controlSize(.small)
                    } else {
                        Button("查看对话") {
                            viewModel.openLocalMarkdown(path: dialoguePath)
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }
                }

                if let summaryPath {
                    if pushDocURL == nil {
                        Button("查看总结") {
                            viewModel.openLocalMarkdown(path: summaryPath)
                        }
                        .buttonStyle(.clerkPrimary)
                        .controlSize(.small)
                    } else {
                        Button("查看总结") {
                            viewModel.openLocalMarkdown(path: summaryPath)
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }
                }

                if let pushDocURL {
                    Button("查看推送文档") {
                        viewModel.openFeishuDoc(urlString: pushDocURL)
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                }

                Button {
                    pendingReprocessRecord = record
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .help("重新处理")

                if workspaceURL != nil {
                    Button {
                        viewModel.openWorkspaceDirectory(for: record)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.clerkSecondary(isIconOnly: true))
                    .controlSize(.small)
                    .help("查看工作目录")
                }

                Button {
                    pendingDeleteRequest = DeleteConfirmationRequest(
                        ids: [record.id],
                        mode: deletionModeForCurrentFilter,
                        singleTitle: displayName
                    )
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true, isDestructive: true))
                .controlSize(.small)
                .help(deleteHelp)
            } else {
                Button("转写处理") {
                    Task { await viewModel.reprocessRecording(id: record.id) }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)

                if workspaceURL != nil {
                    Button {
                        viewModel.openWorkspaceDirectory(for: record)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.clerkSecondary(isIconOnly: true))
                    .controlSize(.small)
                    .help("查看工作目录")
                }

                Button {
                    pendingDeleteRequest = DeleteConfirmationRequest(
                        ids: [record.id],
                        mode: deletionModeForCurrentFilter,
                        singleTitle: displayName
                    )
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true, isDestructive: true))
                .controlSize(.small)
                .help(deleteHelp)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func resolvedErrorMessage(record: RecordingRecord, deliveries: [DeliveryRecord]) -> String? {
        if let err = record.errorMessage, !err.isEmpty {
            return err
        }
        let deliveryErrors = deliveries
            .filter { $0.status == .failed }
            .compactMap { delivery -> String? in
                guard let err = delivery.lastError, !err.isEmpty else { return nil }
                return "\(RecordingDisplay.deliveryChannelLabel(delivery.channelID)): \(err)"
            }
        return deliveryErrors.isEmpty ? nil : deliveryErrors.joined(separator: "\n")
    }
}
