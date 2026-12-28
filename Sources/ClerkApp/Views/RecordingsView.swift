import ClerkCore
import ClerkMacPlatform
import SwiftUI

struct RecordingsView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText: String = ""
    @State private var filter: RecordingFilter = .daily
    @State private var showOnlyFailed: Bool = false
    @State private var expandedErrorIDs: Set<String> = []
    @State private var deliveryPopoverRecordID: String?
    @State private var pendingReprocessRecord: RecordingRecord?
    @State private var pendingRepushRecord: RecordingRecord?
    @State private var configGuidance: (message: String, section: MainSection)?
    @State private var isBatchMode: Bool = false
    @State private var selectedRecordIDs: Set<String> = []
    @State private var pendingDeleteRequest: DeleteConfirmationRequest?
    @State private var highlightedRecordingID: String?
    @State private var pendingScrollRecordingID: String?
    @FocusState private var isSearchFocused: Bool

    enum RecordingFilter: String, CaseIterable, Identifiable {
        case daily = "日常记录"
        case raw = "原始录音"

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

    private var dailyFailureCount: Int {
        viewModel.allRecordings.filter { record in
            record.status == .failed || viewModel.hasFailedDelivery(for: record.id)
        }.count
    }

    private var filteredRecordings: [RecordingRecord] {
        viewModel.allRecordings.filter { record in
            let hasFailedDelivery = viewModel.hasFailedDelivery(for: record.id)
            let isFailure = record.status == .failed || hasFailedDelivery

            switch filter {
            case .daily:
                if record.status != .done && !RecordingDisplay.isInProgress(record.status) && !isFailure {
                    return false
                }
                if showOnlyFailed && !isFailure {
                    return false
                }
            case .raw:
                break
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
        withLifecycleHandlers(mainContent)
            .modifier(RecordingsDialogsModifier(
                viewModel: viewModel,
                filter: filter,
                pendingReprocessRecord: $pendingReprocessRecord,
                pendingRepushRecord: $pendingRepushRecord,
                configGuidance: $configGuidance,
                pendingDeleteRequest: $pendingDeleteRequest,
                deleteDialogTitle: deleteDialogTitle,
                displayTitle: { record in displayTitle(for: record, in: filter) },
                onDeleted: { ids in
                    viewModel.audioPlayer.stopIfPlaying(ids: ids)
                    selectedRecordIDs.subtract(ids)
                    if selectedIDsInCurrentFilter.isEmpty {
                        isBatchMode = false
                    }
                }
            ))
    }

    private func withLifecycleHandlers<V: View>(_ content: V) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = viewModel.toastNotice {
                    toastBanner(toast)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.toastNotice)
            .onKeyPress(.escape) {
                if isBatchMode {
                    isBatchMode = false
                    return .handled
                }
                if !searchText.isEmpty {
                    searchText = ""
                    isSearchFocused = false
                    return .handled
                }
                return .ignored
            }
            .task {
                await viewModel.refreshRecordings()
            }
            .onDisappear {
                viewModel.audioPlayer.stopIfOrigin(.rawList)
            }
            .onChange(of: filter) { _, newFilter in
                selectedRecordIDs.removeAll()
                if newFilter == .raw {
                    showOnlyFailed = false
                } else {
                    viewModel.audioPlayer.stopIfOrigin(.rawList)
                }
            }
            .onChange(of: dailyFailureCount) { _, newCount in
                if newCount == 0 {
                    showOnlyFailed = false
                }
            }
            .onChange(of: viewModel.focusFailedRecordingsRequestID) { _, _ in
                filter = .daily
                showOnlyFailed = (dailyFailureCount > 0)
            }
            .onChange(of: isBatchMode) { _, newValue in
                if !newValue {
                    selectedRecordIDs.removeAll()
                }
            }
    }

    private struct RecordingsDialogsModifier: ViewModifier {
        let viewModel: AppViewModel
        let filter: RecordingFilter
        @Binding var pendingReprocessRecord: RecordingRecord?
        @Binding var pendingRepushRecord: RecordingRecord?
        @Binding var configGuidance: (message: String, section: MainSection)?
        @Binding var pendingDeleteRequest: DeleteConfirmationRequest?
        let deleteDialogTitle: String
        let displayTitle: (RecordingRecord) -> String
        let onDeleted: ([String]) -> Void

        func body(content: Content) -> some View {
            content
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
                    let title = displayTitle(record)
                    Text("将重新执行「\(title)」的整理与归档流程（若启用远端 AI 会再次消耗接口额度）。")
                }
                .confirmationDialog(
                    "确认推送到飞书？",
                    isPresented: Binding(
                        get: { pendingRepushRecord != nil },
                        set: { if !$0 { pendingRepushRecord = nil } }
                    ),
                    presenting: pendingRepushRecord
                ) { record in
                    Button("推送到飞书") {
                        Task { await viewModel.repushRecording(id: record.id) }
                    }
                    Button("取消", role: .cancel) {}
                } message: { record in
                    let title = displayTitle(record)
                    let alreadyPushed = viewModel.pushDocURL(for: record.id) != nil
                    Text(alreadyPushed
                        ? "将为「\(title)」新建一篇飞书云文档并推送文档链接（不会覆盖旧文档）。"
                        : "将为「\(title)」创建飞书云文档并推送文档链接。")
                }
                .alert("需要完善配置", isPresented: Binding(
                    get: { configGuidance != nil },
                    set: { if !$0 { configGuidance = nil } }
                )) {
                    Button("前往设置") {
                        if let section = configGuidance?.section {
                            viewModel.selectedSection = section
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(configGuidance?.message ?? "")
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
                            onDeleted(request.ids)
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: { request in
                    switch request.mode {
                    case .resetToRawUnprocessed:
                        Text("将从当前列表移除，并在「原始录音」中恢复为「未处理」状态；已生成的录音工作目录（含会议总结、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
                    case .hideFromLibrary:
                        Text("将从 Clerk 所有列表中彻底隐藏，自动扫描不再拉取（可在「原始录音」中手动点击「重新拉取」恢复）；已生成的录音工作目录（含会议总结、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
                    }
                }
        }
    }

    private var mainContent: some View {
        VStack(spacing: 0) {
            if let progress = viewModel.activeProgress {
                activeJobBanner(progress)
                Divider()
            }

            toolbar
            Divider()

            if filter == .daily && dailyFailureCount > 0 {
                dailyFailureBanner
                Divider()
            }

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

            if filteredRecordings.isEmpty {
                emptyStateView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(filteredRecordings) { record in
                                recordingRowCard(record)
                                    .id(record.id)
                            }
                        }
                        .padding(16)
                    }
                    .onChange(of: pendingScrollRecordingID) { _, targetID in
                        guard let targetID else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                        highlightedRecordingID = targetID
                        pendingScrollRecordingID = nil
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            if highlightedRecordingID == targetID {
                                withAnimation(.easeOut(duration: 0.3)) {
                                    highlightedRecordingID = nil
                                }
                            }
                        }
                    }
                }
            }

            if filter == .raw && viewModel.hiddenRecordingCount > 0 {
                Divider()
                hiddenRecordingsBanner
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
        let queuedCount = viewModel.queuedRecordingCount
        return HStack(spacing: 8) {
            Image(systemName: "waveform.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text("正在处理：\(progress.title)")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Text("· \(RecordingDisplay.stageLabel(for: progress.status)) \(pct)%")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .monospacedDigit()
            if queuedCount > 0 {
                Text("（队列剩余 \(queuedCount) 条）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
    }

    private func toastBanner(_ toast: AppViewModel.InlineToast) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
            Text(toast.message)
                .font(.subheadline.weight(.medium))
            if let action = toast.action {
                switch action {
                case let .pushToFeishu(recordingID):
                    Button("推送") {
                        viewModel.dismissToast()
                        if let record = viewModel.allRecordings.first(where: { $0.id == recordingID }) {
                            handlePushRequest(for: record)
                        }
                    }
                    .buttonStyle(.clerkLink)
                    .font(.subheadline.weight(.semibold))
                case let .openFeishuDoc(recordingID):
                    if let url = viewModel.pushDocURL(for: recordingID) {
                        Button("打开") {
                            viewModel.dismissToast()
                            viewModel.openFeishuDoc(urlString: url)
                        }
                        .buttonStyle(.clerkLink)
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
            Button {
                viewModel.dismissToast()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private func handleResummarizeRequest(for record: RecordingRecord) {
        if !viewModel.isAIConfiguredForResummarize {
            configGuidance = ("当前未启用或未完整配置远程 AI 模型，请在「远程 AI」设置中完成配置后再触发 AI 总结。", .remoteAI)
            return
        }
        Task { await viewModel.resummarizeRecording(id: record.id) }
    }

    private func handlePushRequest(for record: RecordingRecord) {
        if !viewModel.isFeishuConfiguredForPush {
            configGuidance = ("当前未启用或未完整配置飞书推送凭证，请在「推送」设置中完成配置后再推送。", .push)
            return
        }
        pendingRepushRecord = record
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                TextField("搜索录音标题或路径…", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清除搜索")
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12), lineWidth: 0.75)
            )

            Picker("", selection: $filter) {
                ForEach(RecordingFilter.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)

            Button {
                isBatchMode.toggle()
            } label: {
                Label(isBatchMode ? "完成" : "批量", systemImage: isBatchMode ? "checkmark.circle.fill" : "checklist")
            }
            .buttonStyle(.clerkSecondary(isActive: isBatchMode))
            .disabled(selectableIDsInCurrentFilter.isEmpty && !isBatchMode)
            .help(isBatchMode ? "退出批量操作 (Esc)" : "批量选择并删除录音")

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
            .keyboardShortcut("r", modifiers: .command)
            .disabled(viewModel.isRescanning)
            .help("扫描语音备忘录并刷新列表 (⌘R)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var dailyFailureBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(errorForegroundColor)
                .frame(width: 7, height: 7)

            Text("有 \(dailyFailureCount) 条录音处理或推送失败")
                .font(.caption)
                .foregroundStyle(.primary)

            Spacer()

            Button(showOnlyFailed ? "显示全部" : "仅看失败 (\(dailyFailureCount))") {
                showOnlyFailed.toggle()
            }
            .buttonStyle(.clerkSecondary(isActive: showOnlyFailed))
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.red.opacity(colorScheme == .dark ? 0.12 : 0.06))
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
                Text("\(previewTitles)\(suffix) · iCloud 语音备忘录默认按需下载音频文件。请在 macOS「语音备忘录」中点击播放该录音以触发下载，下载完成后 Clerk 会自动识别并处理。")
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
        if filter == .daily && showOnlyFailed && queryEmpty {
            ContentUnavailableView {
                Label("暂无失败录音", systemImage: "checkmark.circle")
            } description: {
                Text("所有待处理的录音均未出现失败记录。")
            } actions: {
                Button("显示全部") {
                    showOnlyFailed = false
                }
                .buttonStyle(.clerkSecondary)
            }
        } else if filter == .daily && queryEmpty {
            ContentUnavailableView {
                Label("暂无已转写录音", systemImage: "waveform")
            } description: {
                Text("当 iPhone / Apple Watch 语音备忘录同步到本机后，Clerk 会自动识别并生成纪要。")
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

        let isHighlighted = highlightedRecordingID == record.id
        let isThisPlayerActive = filter == .raw && viewModel.audioPlayer.activeRecordingID == record.id

        let badge: (label: String, color: Color)
        if filter == .raw {
            badge = RecordingDisplay.rawTabBadge(for: record.status)
        } else if record.status == .done && hasFailedDelivery {
            badge = ("投递失败", .red)
        } else {
            badge = (RecordingDisplay.stageLabel(for: record.status), RecordingDisplay.statusColor(for: record.status))
        }

        let cardContent = VStack(alignment: .leading, spacing: 8) {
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
                                Text("已生成：\(trimmedSummary)")
                                    .lineLimit(1)
                            } else if filter != .raw {
                                Text("原录音：\(origName)")
                                    .lineLimit(1)
                            }
                        }
                        if filter != .raw && record.attemptCount > 1 {
                            Text("尝试 \(record.attemptCount) 次")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                if !isBatchMode {
                    rowActions(
                        record: record,
                        displayName: displayName,
                        deliveries: deliveries,
                        pushDocURL: pushDocURL,
                        hasFailedDelivery: hasFailedDelivery,
                        isRunning: isRunning
                    )
                }
            }

            if isThisPlayerActive {
                rawInlinePlayerBar()
            }

            if let snapshot = activeSnapshot, filter != .raw {
                HStack(spacing: 8) {
                    ProgressView(value: min(max(snapshot.stageProgress, 0), 1))
                        .progressViewStyle(.linear)
                    if PipelineCoordinator.isCancellableStage(snapshot.status) {
                        Button {
                            Task { await viewModel.cancelRecording(id: record.id) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("取消处理")
                    }
                }
            }

            if let combinedError, !combinedError.isEmpty, filter != .raw {
                errorDetailBox(recordID: record.id, message: combinedError)
            }
        }
        .padding(12)
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.accentColor, lineWidth: 2)
            }
        }
        .clerkSelectableCard(
            isInteractive: isBatchMode && !isRunning,
            isSelected: isSelected
        )

        return Group {
            if isBatchMode {
                cardContent
                    .onTapGesture {
                        guard !isRunning else { return }
                        if selectedRecordIDs.contains(record.id) {
                            selectedRecordIDs.remove(record.id)
                        } else {
                            selectedRecordIDs.insert(record.id)
                        }
                    }
            } else {
                cardContent
                    .onTapGesture(count: 2) {
                        guard !isRunning else { return }
                        openDefaultDocument(for: record)
                    }
                    .contextMenu {
                        recordingMenuItems(
                            record: record,
                            displayName: displayName,
                            pushDocURL: pushDocURL,
                            hasFailedDelivery: hasFailedDelivery,
                            isRunning: isRunning,
                            isContextMenu: true
                        )
                    }
            }
        }
    }

    private func openDefaultDocument(for record: RecordingRecord) {
        viewModel.previewRecording(record, preferredTab: nil)
    }

    private func deliveryPopoverBinding(for recordID: String) -> Binding<Bool> {
        Binding(
            get: { deliveryPopoverRecordID == recordID },
            set: { isPresented in
                if isPresented {
                    deliveryPopoverRecordID = recordID
                } else if deliveryPopoverRecordID == recordID {
                    deliveryPopoverRecordID = nil
                }
            }
        )
    }

    private func deliveryRecordsPopover(
        record: RecordingRecord,
        deliveries: [DeliveryRecord],
        pushDocURL: String?,
        hasFailedDelivery: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("推送记录")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if hasFailedDelivery {
                    Text("有失败项")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(errorForegroundColor)
                }
            }

            Divider()

            if deliveries.isEmpty {
                Text("暂无投递明细记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(deliveries) { delivery in
                        let label = RecordingDisplay.deliveryChannelLabel(delivery.channelID)
                        let symbol = delivery.status == .success
                            ? "checkmark.circle.fill"
                            : (delivery.status == .failed ? "xmark.circle.fill" : "clock")
                        let color: Color = delivery.status == .success
                            ? .green
                            : (delivery.status == .failed ? errorForegroundColor : .secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: symbol)
                                    .font(.caption)
                                    .foregroundStyle(color)
                                Text(label)
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(deliveryStatusLabel(delivery.status))
                                    .font(.caption2)
                                    .foregroundStyle(color)
                            }

                            if delivery.status == .failed,
                               let err = delivery.lastError?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !err.isEmpty {
                                HStack(alignment: .top, spacing: 6) {
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(errorForegroundColor)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button("复制") {
                                        viewModel.copyToClipboard(err)
                                    }
                                    .buttonStyle(.clerkLink)
                                    .font(.caption)
                                }
                                .padding(6)
                                .background(
                                    Color.red.opacity(colorScheme == .dark ? 0.14 : 0.07),
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                            }
                        }
                    }
                }
            }

            if pushDocURL != nil || hasFailedDelivery {
                Divider()
                HStack(spacing: 8) {
                    if let pushDocURL {
                        Button("打开飞书文档") {
                            deliveryPopoverRecordID = nil
                            viewModel.openFeishuDoc(urlString: pushDocURL)
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }

                    Spacer()

                    if hasFailedDelivery {
                        Button("重试失败项") {
                            deliveryPopoverRecordID = nil
                            Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                        }
                        .buttonStyle(.clerkPrimary)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
    }

    private func deliveryStatusLabel(_ status: DeliveryStatus) -> String {
        switch status {
        case .success: return "成功"
        case .failed: return "失败"
        case .pending: return "等待中"
        }
    }

    private var errorForegroundColor: Color {
        colorScheme == .dark ? Color(red: 1.0, green: 0.48, blue: 0.45) : .red
    }

    private func errorDetailBox(recordID: String, message: String) -> some View {
        let isExpanded = expandedErrorIDs.contains(recordID)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(errorForegroundColor)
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
                .font(.caption)

                Button("复制") {
                    viewModel.copyToClipboard(message)
                }
                .buttonStyle(.clerkLink)
                .font(.caption)
            }
        }
        .padding(8)
        .background(Color.red.opacity(colorScheme == .dark ? 0.14 : 0.07), in: RoundedRectangle(cornerRadius: 6))
    }

    private func rawPlayButton(for record: RecordingRecord, isPlaying: Bool) -> some View {
        Button {
            viewModel.audioPlayer.togglePlayback(
                recordingID: record.id,
                primaryPath: record.sourcePath,
                fallbackURL: viewModel.workspaceAudioFallbackURL(for: record),
                origin: .rawList
            )
        } label: {
            Label(isPlaying ? "暂停" : "试听", systemImage: isPlaying ? "pause.fill" : "play.fill")
        }
        .buttonStyle(.clerkSecondary)
        .controlSize(.small)
        .help(isPlaying ? "暂停试听" : "试听原录音")
    }

    @ViewBuilder
    private func rawInlinePlayerBar() -> some View {
        let audioPlayer = viewModel.audioPlayer
        if let err = audioPlayer.errorMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    audioPlayer.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        } else {
            HStack(spacing: 8) {
                Text(RecordingDisplay.formatDuration(audioPlayer.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { audioPlayer.currentTime },
                        set: { audioPlayer.seek(to: $0) }
                    ),
                    in: 0...max(audioPlayer.duration, 0.1)
                )
                .controlSize(.small)

                Text(RecordingDisplay.formatDuration(audioPlayer.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .leading)

                Button {
                    audioPlayer.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help("停止播放")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func jumpToDailyRecord(id: String) {
        viewModel.audioPlayer.stopIfOrigin(.rawList)
        searchText = ""
        showOnlyFailed = false
        filter = .daily
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            pendingScrollRecordingID = id
        }
    }

    @ViewBuilder
    private func rowActions(
        record: RecordingRecord,
        displayName: String,
        deliveries: [DeliveryRecord],
        pushDocURL: String?,
        hasFailedDelivery: Bool,
        isRunning: Bool
    ) -> some View {
        let dialoguePath = viewModel.dialogueMarkdownPath(for: record)
        let summaryPath = viewModel.summaryMarkdownPath(for: record)
        let showDeliveryButton = !deliveries.isEmpty || pushDocURL != nil

        let isThisPlaying = viewModel.audioPlayer.activeRecordingID == record.id && viewModel.audioPlayer.isPlaying

        HStack(spacing: 6) {
            if filter == .raw {
                rawPlayButton(for: record, isPlaying: isThisPlaying)

                if record.status == .ignoredExisting {
                    Button("转写处理") {
                        Task { await viewModel.reprocessRecording(id: record.id) }
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                } else {
                    Button("查看记录") {
                        jumpToDailyRecord(id: record.id)
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            } else if isRunning {
                Text("处理中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if record.status == .cancelled {
                Button("重试") {
                    Task { await viewModel.reprocessRecording(id: record.id, forceFresh: false) }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            } else if record.status == .failed || hasFailedDelivery {
                Button("重试") {
                    Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)

                if showDeliveryButton {
                    deliveryRecordsButton(
                        record: record,
                        deliveries: deliveries,
                        pushDocURL: pushDocURL,
                        hasFailedDelivery: hasFailedDelivery
                    )
                }

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            } else if record.status == .done {
                if summaryPath != nil {
                    Button("查看总结") {
                        viewModel.previewRecording(record, preferredTab: .summary)
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                } else if dialoguePath != nil {
                    Button("查看对话") {
                        viewModel.previewRecording(record, preferredTab: .dialogue)
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                }

                if showDeliveryButton {
                    deliveryRecordsButton(
                        record: record,
                        deliveries: deliveries,
                        pushDocURL: pushDocURL,
                        hasFailedDelivery: hasFailedDelivery
                    )
                }

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            } else {
                Button("转写处理") {
                    Task { await viewModel.reprocessRecording(id: record.id) }
                }
                .buttonStyle(.clerkPrimary)
                .controlSize(.small)

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            }
        }
    }

    private func deliveryRecordsButton(
        record: RecordingRecord,
        deliveries: [DeliveryRecord],
        pushDocURL: String?,
        hasFailedDelivery: Bool
    ) -> some View {
        Button {
            deliveryPopoverRecordID = (deliveryPopoverRecordID == record.id) ? nil : record.id
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "paperplane")
                Text("推送记录")
                if hasFailedDelivery {
                    Circle()
                        .fill(errorForegroundColor)
                        .frame(width: 6, height: 6)
                }
            }
        }
        .buttonStyle(.clerkSecondary)
        .controlSize(.small)
        .popover(isPresented: deliveryPopoverBinding(for: record.id), arrowEdge: .bottom) {
            deliveryRecordsPopover(
                record: record,
                deliveries: deliveries,
                pushDocURL: pushDocURL,
                hasFailedDelivery: hasFailedDelivery
            )
        }
    }

    private func moreActionsMenu(
        record: RecordingRecord,
        displayName: String,
        pushDocURL: String?,
        hasFailedDelivery: Bool,
        isRunning: Bool
    ) -> some View {
        Menu {
            recordingMenuItems(
                record: record,
                displayName: displayName,
                pushDocURL: pushDocURL,
                hasFailedDelivery: hasFailedDelivery,
                isRunning: isRunning,
                isContextMenu: false
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .background(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14), lineWidth: 0.75)
        )
        .help("更多操作")
    }

    @ViewBuilder
    private func recordingMenuItems(
        record: RecordingRecord,
        displayName: String,
        pushDocURL: String?,
        hasFailedDelivery: Bool,
        isRunning: Bool,
        isContextMenu: Bool
    ) -> some View {
        let workspaceURL = viewModel.workspaceDirectoryURL(for: record)
        let dialoguePath = viewModel.dialogueMarkdownPath(for: record)
        let summaryPath = viewModel.summaryMarkdownPath(for: record)
        let deleteTitle = filter == .raw ? "删除并隐藏" : "删除"

        if filter == .raw {
            let isThisPlaying = viewModel.audioPlayer.activeRecordingID == record.id && viewModel.audioPlayer.isPlaying
            Button(isThisPlaying ? "暂停" : "播放") {
                viewModel.audioPlayer.togglePlayback(
                    recordingID: record.id,
                    primaryPath: record.sourcePath,
                    fallbackURL: viewModel.workspaceAudioFallbackURL(for: record),
                    origin: .rawList
                )
            }
            if record.status == .ignoredExisting {
                Button("转写处理") {
                    Task { await viewModel.reprocessRecording(id: record.id) }
                }
            } else {
                Button("在日常记录中查看") {
                    jumpToDailyRecord(id: record.id)
                }
            }
            if FileManager.default.fileExists(atPath: record.sourcePath) {
                Button("在访达中显示原音频") {
                    viewModel.revealInFinder(path: record.sourcePath)
                }
            }
            Divider()
            Button(deleteTitle, role: .destructive) {
                pendingDeleteRequest = DeleteConfirmationRequest(
                    ids: [record.id],
                    mode: .hideFromLibrary,
                    singleTitle: displayName
                )
            }
        } else if isRunning {
            if workspaceURL != nil {
                Button("查看工作目录") {
                    viewModel.openWorkspaceDirectory(for: record)
                }
            }
        } else if record.status == .failed || hasFailedDelivery {
            if isContextMenu {
                Button("重试") {
                    Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                }
                Divider()
            }

            let hasDocItems = (dialoguePath != nil) || (summaryPath != nil) || (pushDocURL != nil)
            if dialoguePath != nil {
                Button("查看对话") {
                    viewModel.previewRecording(record, preferredTab: .dialogue)
                }
            }
            if summaryPath != nil {
                Button("查看总结") {
                    viewModel.previewRecording(record, preferredTab: .summary)
                }
            }
            if summaryPath != nil || dialoguePath != nil {
                Button("用外部应用打开") {
                    viewModel.openDefaultExternalMarkdown(for: record)
                }
            }
            if let pushDocURL {
                Button("打开飞书文档") {
                    viewModel.openFeishuDoc(urlString: pushDocURL)
                }
            }
            if hasDocItems {
                Divider()
            }

            if let transcriptPath = record.transcriptJSONPath,
               FileManager.default.fileExists(atPath: transcriptPath) {
                Button("重新 AI 总结") {
                    handleResummarizeRequest(for: record)
                }
            }
            if let artifactPath = record.artifactJSONPath,
               FileManager.default.fileExists(atPath: artifactPath) {
                Button(pushDocURL != nil ? "重新推送到飞书" : "推送到飞书") {
                    handlePushRequest(for: record)
                }
            }
            Button("重新处理") {
                pendingReprocessRecord = record
            }
            if workspaceURL != nil {
                Button("查看工作目录") {
                    viewModel.openWorkspaceDirectory(for: record)
                }
            }
            Divider()
            Button(deleteTitle, role: .destructive) {
                pendingDeleteRequest = DeleteConfirmationRequest(
                    ids: [record.id],
                    mode: deletionModeForCurrentFilter,
                    singleTitle: displayName
                )
            }
        } else if record.status == .done {
            if isContextMenu {
                if summaryPath != nil {
                    Button("查看总结") {
                        viewModel.previewRecording(record, preferredTab: .summary)
                    }
                } else if dialoguePath != nil {
                    Button("查看对话") {
                        viewModel.previewRecording(record, preferredTab: .dialogue)
                    }
                }
            }

            let showDialogueItem = (summaryPath != nil) && (dialoguePath != nil)
            let hasAnyLocalDoc = (summaryPath != nil) || (dialoguePath != nil)
            let hasDocItems = showDialogueItem || hasAnyLocalDoc || (pushDocURL != nil)
            if showDialogueItem {
                Button("查看对话") {
                    viewModel.previewRecording(record, preferredTab: .dialogue)
                }
            }
            if hasAnyLocalDoc {
                Button("用外部应用打开") {
                    viewModel.openDefaultExternalMarkdown(for: record)
                }
            }
            if let pushDocURL {
                Button("打开飞书文档") {
                    viewModel.openFeishuDoc(urlString: pushDocURL)
                }
            }
            if hasDocItems {
                Divider()
            }

            if let transcriptPath = record.transcriptJSONPath,
               FileManager.default.fileExists(atPath: transcriptPath) {
                Button("重新 AI 总结") {
                    handleResummarizeRequest(for: record)
                }
            }
            if let artifactPath = record.artifactJSONPath,
               FileManager.default.fileExists(atPath: artifactPath) {
                Button(pushDocURL != nil ? "重新推送到飞书" : "推送到飞书") {
                    handlePushRequest(for: record)
                }
            }
            Button("重新处理") {
                pendingReprocessRecord = record
            }
            if workspaceURL != nil {
                Button("查看工作目录") {
                    viewModel.openWorkspaceDirectory(for: record)
                }
            }
            Divider()
            Button(deleteTitle, role: .destructive) {
                pendingDeleteRequest = DeleteConfirmationRequest(
                    ids: [record.id],
                    mode: deletionModeForCurrentFilter,
                    singleTitle: displayName
                )
            }
        } else {
            if isContextMenu {
                Button("转写处理") {
                    Task { await viewModel.reprocessRecording(id: record.id) }
                }
                Divider()
            }
            if workspaceURL != nil {
                Button("查看工作目录") {
                    viewModel.openWorkspaceDirectory(for: record)
                }
                Divider()
            }
            Button(deleteTitle, role: .destructive) {
                pendingDeleteRequest = DeleteConfirmationRequest(
                    ids: [record.id],
                    mode: deletionModeForCurrentFilter,
                    singleTitle: displayName
                )
            }
        }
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
