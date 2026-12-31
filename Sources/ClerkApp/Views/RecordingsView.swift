import ClerkCore
import ClerkMacPlatform
import SwiftUI

struct RecordingsView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText: String = ""
    @State private var filter: RecordingFilter = .daily
    @State private var timeFilter: RecordingTimeFilter = .all
    @State private var showTimeFilterPopover: Bool = false
    @State private var showOnlyFailed: Bool = false
    @State private var expandedErrorIDs: Set<String> = []
    @State private var deliveryPopoverRecordID: String?
    @State private var pendingReprocessRecord: RecordingRecord?
    @State private var pendingRepushRequest: RepushConfirmationRequest?
    @State private var configGuidance: (message: String, section: MainSection)?
    @State private var isBatchMode: Bool = false
    @State private var selectedRecordIDs: Set<String> = []
    @State private var pendingDeleteRequest: DeleteConfirmationRequest?
    @State private var highlightedRecordingID: String?
    @State private var pendingScrollRecordingID: String?
    @FocusState private var isSearchFocused: Bool

    enum RecordingFilter: String, CaseIterable, Identifiable {
        case daily = "录音纪要"
        case raw = "原始录音"

        var id: String { rawValue }
    }

    private struct DeleteConfirmationRequest: Identifiable {
        let id = UUID()
        let ids: [String]
        let mode: RecordingDeletionMode
        let singleTitle: String?
    }

    private struct RepushConfirmationRequest: Identifiable {
        let id = UUID()
        let record: RecordingRecord
        let providers: Set<PushProvider>
    }

    private var deletionModeForCurrentFilter: RecordingDeletionMode {
        filter == .raw ? .hideFromLibrary : .resetToRawUnprocessed
    }

    private var dailyFailureCount: Int {
        viewModel.allRecordings.filter { record in
            record.status == .failed || viewModel.hasFailedDelivery(for: record.id)
        }.count
    }

    private var tabBaseRecordings: [RecordingRecord] {
        viewModel.allRecordings.filter { record in
            let hasFailedDelivery = viewModel.hasFailedDelivery(for: record.id)
            let isFailure = record.status == .failed || hasFailedDelivery

            switch filter {
            case .daily:
                return record.status == .done || RecordingDisplay.isInProgress(record.status) || isFailure
            case .raw:
                return true
            }
        }
    }

    private var availableMonths: [AvailableRecordingMonth] {
        RecordingTimeOrganization.availableMonths(from: tabBaseRecordings)
    }

    private var recordingDays: Set<RecordingCalendarDay> {
        RecordingTimeOrganization.recordingDays(from: tabBaseRecordings)
    }

    private var filteredRecordings: [RecordingRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return tabBaseRecordings.filter { record in
            if filter == .daily && showOnlyFailed {
                let hasFailedDelivery = viewModel.hasFailedDelivery(for: record.id)
                let isFailure = record.status == .failed || hasFailedDelivery
                if !isFailure {
                    return false
                }
            }

            if !timeFilter.matches(record.recordedAt) {
                return false
            }

            guard !query.isEmpty else { return true }
            let name = record.title ?? URL(fileURLWithPath: record.sourcePath).lastPathComponent
            let summary = record.summaryTitle ?? ""
            return name.localizedCaseInsensitiveContains(query)
                || summary.localizedCaseInsensitiveContains(query)
                || RecordingTimeOrganization.matchesNaturalDateQuery(record.recordedAt, query: query)
                || record.sourcePath.localizedCaseInsensitiveContains(query)
        }
    }

    private var groupedFilteredRecordings: [RecordingTimeSection] {
        RecordingTimeOrganization.group(filteredRecordings)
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
                pendingRepushRequest: $pendingRepushRequest,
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
                if timeFilter.isActive {
                    timeFilter = .all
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
                timeFilter = .all
                searchText = ""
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
        @Binding var pendingRepushRequest: RepushConfirmationRequest?
        @Binding var configGuidance: (message: String, section: MainSection)?
        @Binding var pendingDeleteRequest: DeleteConfirmationRequest?
        let deleteDialogTitle: String
        let displayTitle: (RecordingRecord) -> String
        let onDeleted: ([String]) -> Void

        private var repushDialogTitle: String {
            guard let request = pendingRepushRequest else { return "确认推送？" }
            if request.providers == [.feishu] {
                return "确认推送到飞书？"
            }
            if request.providers == [.localDirectory] {
                return "确认导出到本地目录？"
            }
            return "确认推送到已启用渠道？"
        }

        private func repushConfirmButtonTitle(for providers: Set<PushProvider>) -> String {
            if providers == [.feishu] { return "推送到飞书" }
            if providers == [.localDirectory] { return "导出到本地目录" }
            return "立即推送"
        }

        private func repushDialogMessage(for request: RepushConfirmationRequest) -> String {
            let title = displayTitle(request.record)
            if request.providers == [.feishu] {
                let alreadyPushed = viewModel.pushDocURL(for: request.record.id) != nil
                return alreadyPushed
                    ? "将为「\(title)」新建一篇飞书云文档并推送文档链接（不会覆盖旧文档）。"
                    : "将为「\(title)」创建飞书云文档并推送文档链接。"
            }
            if request.providers == [.localDirectory] {
                let alreadyExported = viewModel.exportedLocalFilePath(for: request.record.id) != nil
                return alreadyExported
                    ? "将为「\(title)」导出新的标准 Markdown 会议纪要（同名自动追加 _2 等序号，不覆盖旧文件）。"
                    : "将为「\(title)」导出标准 Markdown 会议纪要到目标目录。"
            }
            let names = PushProvider.allCases.filter { request.providers.contains($0) }.map(\.displayName).joined(separator: "、")
            return "将向 \(names) 推送「\(title)」（已有文件或飞书文档均不会覆盖）。"
        }

        func body(content: Content) -> some View {
            content
                .confirmationDialog(
                    "确认重新转写并整理这条录音？",
                    isPresented: Binding(
                        get: { pendingReprocessRecord != nil },
                        set: { if !$0 { pendingReprocessRecord = nil } }
                    ),
                    presenting: pendingReprocessRecord
                ) { record in
                    Button("重新转写并整理", role: .destructive) {
                        Task { await viewModel.reprocessRecording(id: record.id, forceFresh: true) }
                    }
                    Button("取消", role: .cancel) {}
                } message: { record in
                    let title = displayTitle(record)
                    Text("将重新执行「\(title)」的转写与整理归档流程（若启用 AI 纪要会再次消耗接口额度）。")
                }
                .confirmationDialog(
                    repushDialogTitle,
                    isPresented: Binding(
                        get: { pendingRepushRequest != nil },
                        set: { if !$0 { pendingRepushRequest = nil } }
                    ),
                    presenting: pendingRepushRequest
                ) { request in
                    Button(repushConfirmButtonTitle(for: request.providers)) {
                        Task { await viewModel.repushRecording(id: request.record.id, providers: request.providers) }
                    }
                    Button("取消", role: .cancel) {}
                } message: { request in
                    Text(repushDialogMessage(for: request))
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
                        Text("将从当前列表移除，并在「原始录音」中恢复为「未处理」状态；已生成的录音工作目录（含会议纪要、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
                    case .hideFromLibrary:
                        Text("将从 Clerk 所有列表中彻底隐藏，自动扫描不再拉取（可在「原始录音」中手动点击「重新拉取」恢复）；已生成的录音工作目录（含会议纪要、对话实录、音频副本与调试日志）将移入废纸篓（不会删除语音备忘录原音频）。")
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

            if timeFilter.isActive || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                activeFilterSummaryBar
                Divider()
            }

            if filter == .daily && dailyFailureCount > 0 {
                dailyFailureBanner
                Divider()
            }

            if viewModel.isWaitingForVoiceMemosDirectory {
                voiceMemosDirectoryMissingBanner
                Divider()
            } else if !viewModel.pendingCloudRecordings.isEmpty {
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
                    .background(ClerkDesign.Surface.canvasBackground(for: colorScheme))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(groupedFilteredRecordings) { section in
                                Section {
                                    VStack(spacing: ClerkDesign.Spacing.cardGap) {
                                        ForEach(section.records) { record in
                                            recordingRowCard(record)
                                                .id(record.id)
                                        }
                                    }
                                    .padding(.horizontal, ClerkDesign.Spacing.pageHorizontal)
                                    .padding(.top, 10)
                                    .padding(.bottom, ClerkDesign.Spacing.sectionGap)
                                } header: {
                                    timeSectionHeader(section)
                                }
                            }
                        }
                    }
                    .background(ClerkDesign.Surface.canvasBackground(for: colorScheme))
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

    private var activeFilterSummaryBar: some View {
        HStack(spacing: 8) {
            Text("已筛选 · 共 \(filteredRecordings.count) 条录音")
                .font(ClerkDesign.Typography.cardMeta)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("清除筛选") {
                searchText = ""
                timeFilter = .all
            }
            .buttonStyle(.clerkLink)
            .font(ClerkDesign.Typography.cardMeta.weight(.medium))
        }
        .padding(.horizontal, ClerkDesign.Spacing.pageHorizontal)
        .padding(.vertical, 6)
        .background(ClerkDesign.Surface.canvasBackground(for: colorScheme))
    }

    private func timeSectionHeader(_ section: RecordingTimeSection) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(section.title)
                    .font(ClerkDesign.Typography.sectionHeader)
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(section.records.count) 条")
                    .font(ClerkDesign.Typography.sectionCount)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.top, 10)
            .padding(.bottom, 6)

            Divider()
                .opacity(0.55)
        }
        .padding(.horizontal, ClerkDesign.Spacing.pageHorizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                ClerkDesign.Surface.stickyHeaderScrim(for: colorScheme)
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
                case let .pushToExternal(recordingID):
                    Button("推送") {
                        viewModel.dismissToast()
                        if let record = viewModel.allRecordings.first(where: { $0.id == recordingID }) {
                            handlePushRequest(for: record, providers: Set(viewModel.configuredPushProviders))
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
                case let .revealLocalExport(recordingID):
                    if let path = viewModel.exportedLocalFilePath(for: recordingID),
                       FileManager.default.fileExists(atPath: path) {
                        Button("查看") {
                            viewModel.dismissToast()
                            viewModel.revealInFinder(path: path)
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
            configGuidance = ("当前未启用或未完整配置 AI 纪要模型，请在「AI 纪要」设置中完成配置后再生成。", .remoteAI)
            return
        }
        Task { await viewModel.resummarizeRecording(id: record.id) }
    }

    private func handlePushRequest(for record: RecordingRecord, providers: Set<PushProvider>? = nil) {
        let configured = Set(viewModel.configuredPushProviders)
        let target = providers.map { $0.intersection(configured) } ?? configured
        if target.isEmpty {
            configGuidance = ("当前未启用或未完整配置任何推送渠道，请在「推送配置」中完成设置后再推送。", .push)
            return
        }
        pendingRepushRequest = RepushConfirmationRequest(record: record, providers: target)
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                TextField("搜索录音标题…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isSearchFocused)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清除搜索")
                    .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minHeight: ClerkDesign.Spacing.toolbarHeight)
            .background(
                RoundedRectangle(cornerRadius: ClerkDesign.Radius.control, style: .continuous)
                    .fill(ClerkDesign.Surface.controlFill(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClerkDesign.Radius.control, style: .continuous)
                    .stroke(ClerkDesign.Surface.controlBorder(for: colorScheme), lineWidth: 0.75)
            )

            HStack(spacing: 4) {
                Button {
                    showTimeFilterPopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                        Text(timeFilter.buttonLabel())
                            .monospacedDigit()
                            .lineLimit(1)
                        if !timeFilter.isActive {
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.clerkSecondary(isActive: timeFilter.isActive))
                .help("按时间筛选录音")
                .popover(isPresented: $showTimeFilterPopover, arrowEdge: .bottom) {
                    RecordingTimeFilterPopover(
                        selection: $timeFilter,
                        availableMonths: availableMonths,
                        recordingDays: recordingDays,
                        onDismiss: { showTimeFilterPopover = false }
                    )
                }

                if timeFilter.isActive {
                    Button {
                        timeFilter = .all
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("清除时间筛选")
                    .accessibilityLabel("清除时间筛选")
                }
            }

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
            .help(isBatchMode ? "退出批量操作 (Esc)" : "批量选择并删除录音")

            Button {
                viewModel.openArchiveDirectory()
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.clerkSecondary(isIconOnly: true))
            .help("打开本地归档目录")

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
        .padding(.horizontal, ClerkDesign.Spacing.pageHorizontal)
        .padding(.vertical, 11)
        .background(ClerkDesign.Surface.toolbarBackground(for: colorScheme))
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

    private var voiceMemosDirectoryMissingBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title3)
                .foregroundStyle(.orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text("尚未检测到本机「语音备忘录」目录")
                    .font(.subheadline.weight(.semibold))
                Text("请前往「系统设置 → Apple 账户 → iCloud → 语音备忘录」开启同步，或打开本机「语音备忘录」新建一条录音。目录就绪后会自动识别新录音（历史存量默认跳过，不打扰）。")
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

                Button("立即扫描") {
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
        let hasActiveFilter = !queryEmpty || timeFilter.isActive
        if filter == .daily && showOnlyFailed && !hasActiveFilter {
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
        } else if filter == .daily && !hasActiveFilter {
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
        } else if filter == .raw && !hasActiveFilter {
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
            ContentUnavailableView {
                Label("无匹配录音", systemImage: "waveform.slash")
            } description: {
                Text("尝试调整搜索关键词、时间范围或切换状态筛选。")
            } actions: {
                Button("清除筛选") {
                    searchText = ""
                    timeFilter = .all
                    showOnlyFailed = false
                }
                .buttonStyle(.clerkSecondary)
            }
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
            badge = ("推送失败", .red)
        } else {
            badge = (RecordingDisplay.stageLabel(for: record.status), RecordingDisplay.statusColor(for: record.status))
        }

        let cardContent = VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                if isBatchMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isRunning ? Color.secondary.opacity(0.35) : (isSelected ? Color.accentColor : Color.secondary))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(displayName)
                            .font(ClerkDesign.Typography.cardTitle)
                            .lineLimit(1)

                        Text(badge.label)
                            .font(ClerkDesign.Typography.cardBadge)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(badge.color.opacity(colorScheme == .dark ? 0.22 : 0.14), in: Capsule())
                            .foregroundStyle(badge.color)
                    }

                    HStack(spacing: 14) {
                        Label(RecordingDisplay.formatCardDate(record.recordedAt), systemImage: "calendar")
                            .monospacedDigit()
                            .foregroundStyle(ClerkDesign.Surface.cardMetaPrimary(for: colorScheme))
                        Label(RecordingDisplay.formatDuration(record.durationSeconds), systemImage: "clock")
                            .monospacedDigit()
                            .foregroundStyle(ClerkDesign.Surface.cardMetaPrimary(for: colorScheme))
                        if hasDistinctSummary {
                            if filter == .raw, let trimmedSummary {
                                Text("已生成：\(trimmedSummary)")
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if filter != .raw {
                                Text("原录音：\(origName)")
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        if filter != .raw && record.status == .failed && record.attemptCount > 1 {
                            Text("尝试 \(record.attemptCount) 次")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(ClerkDesign.Typography.cardMeta)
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
        .padding(.horizontal, ClerkDesign.Spacing.cardPaddingHorizontal)
        .padding(.vertical, ClerkDesign.Spacing.cardPaddingVertical)
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: ClerkDesign.Radius.card, style: .continuous)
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

    private func pushControlPopover(
        record: RecordingRecord,
        deliveries: [DeliveryRecord],
        pushDocURL: String?,
        hasFailedDelivery: Bool
    ) -> some View {
        let canPushArtifact = record.artifactJSONPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        let hasSummary = viewModel.summaryMarkdownPath(for: record) != nil

        let feishuConfigured = viewModel.isPushProviderConfigured(.feishu)
        let feishuDeliveries = deliveries.filter {
            $0.channelID == "feishu_doc" || $0.channelID == "feishu_bot_card" || $0.channelID == "feishu_webhook"
        }
        let feishuFailedError = feishuDeliveries
            .filter { $0.status == .failed }
            .compactMap { $0.lastError?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let feishuHasFailed = feishuDeliveries.contains(where: { $0.status == .failed })
        let feishuIsPending = feishuDeliveries.contains(where: { $0.status == .pending })

        let localDirConfigured = viewModel.isPushProviderConfigured(.localDirectory)
        let localDirDeliveries = deliveries.filter { $0.channelID == LocalDirectoryArchive.channelID }
        let exportedLocalPath = viewModel.exportedLocalFilePath(for: record.id)
        let exportedLocalExists = exportedLocalPath.map { FileManager.default.fileExists(atPath: $0) } ?? false
        let localDirFailedError = localDirDeliveries
            .filter { $0.status == .failed }
            .compactMap { $0.lastError?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let localDirHasFailed = localDirDeliveries.contains(where: { $0.status == .failed })
        let localDirIsPending = localDirDeliveries.contains(where: { $0.status == .pending })

        let eligibleProviders: [PushProvider] = {
            var items: [PushProvider] = []
            if localDirConfigured && canPushArtifact && hasSummary {
                items.append(.localDirectory)
            }
            if feishuConfigured && canPushArtifact {
                items.append(.feishu)
            }
            return items
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("推送")
                    .font(ClerkDesign.Typography.popoverTitle)
                Spacer()
                if hasFailedDelivery {
                    Text("有失败项")
                        .font(ClerkDesign.Typography.cardBadge)
                        .foregroundStyle(errorForegroundColor)
                }
            }

            Divider()

            VStack(spacing: 10) {
                // 本地目录渠道（固定第一位）
                pushChannelRow(
                    title: "本地目录",
                    icon: "folder",
                    status: localDirChannelStatus(
                        configured: localDirConfigured,
                        hasSummary: hasSummary,
                        hasFailed: localDirHasFailed,
                        isPending: localDirIsPending,
                        hasExported: exportedLocalPath != nil
                    ),
                    errorText: localDirHasFailed ? localDirFailedError : nil
                ) {
                    if let exportedLocalPath {
                        Button("查看") {
                            deliveryPopoverRecordID = nil
                            viewModel.revealInFinder(path: exportedLocalPath)
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                        .disabled(!exportedLocalExists)
                        .help(exportedLocalExists ? "在访达中定位已导出的 Markdown 文件" : "导出文件可能已被移动或删除")
                    }

                    if !localDirConfigured {
                        Button("去配置") {
                            deliveryPopoverRecordID = nil
                            viewModel.selectedSection = .push
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    } else if localDirHasFailed {
                        Button("重试") {
                            deliveryPopoverRecordID = nil
                            Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                        }
                        .buttonStyle(.clerkPrimary)
                        .controlSize(.small)
                    } else if canPushArtifact && hasSummary {
                        Button(exportedLocalPath != nil ? "重新导出" : "导出") {
                            deliveryPopoverRecordID = nil
                            handlePushRequest(for: record, providers: [.localDirectory])
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }
                }

                Divider()
                    .opacity(0.6)

                // 飞书渠道
                pushChannelRow(
                    title: "飞书",
                    icon: "doc.richtext",
                    status: feishuChannelStatus(
                        configured: feishuConfigured,
                        hasFailed: feishuHasFailed,
                        isPending: feishuIsPending,
                        hasDoc: pushDocURL != nil
                    ),
                    errorText: feishuHasFailed ? feishuFailedError : nil
                ) {
                    if let pushDocURL {
                        Button("打开") {
                            deliveryPopoverRecordID = nil
                            viewModel.openFeishuDoc(urlString: pushDocURL)
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }

                    if !feishuConfigured {
                        Button("去配置") {
                            deliveryPopoverRecordID = nil
                            viewModel.selectedSection = .push
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    } else if feishuHasFailed {
                        Button("重试") {
                            deliveryPopoverRecordID = nil
                            Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                        }
                        .buttonStyle(.clerkPrimary)
                        .controlSize(.small)
                    } else if canPushArtifact {
                        Button(pushDocURL != nil ? "重推" : "推送") {
                            deliveryPopoverRecordID = nil
                            handlePushRequest(for: record, providers: [.feishu])
                        }
                        .buttonStyle(.clerkSecondary)
                        .controlSize(.small)
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button("推送配置") {
                    deliveryPopoverRecordID = nil
                    viewModel.selectedSection = .push
                }
                .buttonStyle(.clerkLink)
                .font(ClerkDesign.Typography.cardMeta)

                Spacer()

                if hasFailedDelivery {
                    Button("重试失败项") {
                        deliveryPopoverRecordID = nil
                        Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                    }
                    .buttonStyle(.clerkPrimary)
                    .controlSize(.small)
                } else if eligibleProviders.count >= 2 {
                    Button("推送到全部") {
                        deliveryPopoverRecordID = nil
                        handlePushRequest(for: record, providers: Set(eligibleProviders))
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 356, alignment: .leading)
    }

    private func feishuChannelStatus(
        configured: Bool,
        hasFailed: Bool,
        isPending: Bool,
        hasDoc: Bool
    ) -> (label: String, color: Color, icon: String) {
        if hasFailed { return ("推送失败", errorForegroundColor, "xmark.circle.fill") }
        if isPending { return ("推送中", .secondary, "clock") }
        if hasDoc { return ("已推送", .green, "checkmark.circle.fill") }
        if !configured { return ("未配置", .secondary, "minus.circle") }
        return ("未推送", .secondary, "circle")
    }

    private func localDirChannelStatus(
        configured: Bool,
        hasSummary: Bool,
        hasFailed: Bool,
        isPending: Bool,
        hasExported: Bool
    ) -> (label: String, color: Color, icon: String) {
        if hasFailed { return ("导出失败", errorForegroundColor, "xmark.circle.fill") }
        if isPending { return ("导出中", .secondary, "clock") }
        if hasExported { return ("已导出", .green, "checkmark.circle.fill") }
        if !configured { return ("未配置", .secondary, "minus.circle") }
        if !hasSummary { return ("需 AI 纪要", .orange, "exclamationmark.circle") }
        return ("未导出", .secondary, "circle")
    }

    private func pushChannelRow<Actions: View>(
        title: String,
        icon: String,
        status: (label: String, color: Color, icon: String),
        errorText: String?,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        Image(systemName: status.icon)
                            .font(.system(size: 10.5))
                        Text(status.label)
                            .font(ClerkDesign.Typography.helperText)
                    }
                    .foregroundStyle(status.color)
                }

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    actions()
                }
            }

            if let errorText {
                HStack(alignment: .top, spacing: 6) {
                    Text(errorText)
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(errorForegroundColor)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("复制") {
                        viewModel.copyToClipboard(errorText)
                    }
                    .buttonStyle(.clerkLink)
                    .font(ClerkDesign.Typography.helperText)
                }
                .padding(7)
                .background(
                    Color.red.opacity(colorScheme == .dark ? 0.14 : 0.07),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
            }
        }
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
        .buttonStyle(.clerkSecondary(isCardAction: true))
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
        timeFilter = .all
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

        HStack(spacing: ClerkDesign.Spacing.cardActionSpacing) {
            if filter == .raw {
                rawPlayButton(for: record, isPlaying: isThisPlaying)

                if record.status == .ignoredExisting {
                    Button("转写处理") {
                        Task { await viewModel.reprocessRecording(id: record.id) }
                    }
                    .buttonStyle(.clerkPrimary(isCardAction: true))
                } else if record.status == .done && (summaryPath != nil || dialoguePath != nil) {
                    Button("查看纪要") {
                        viewModel.previewRecording(record, preferredTab: summaryPath != nil ? .summary : .dialogue)
                    }
                    .buttonStyle(.clerkSecondary(isCardAction: true))
                } else {
                    Button("查看进度") {
                        jumpToDailyRecord(id: record.id)
                    }
                    .buttonStyle(.clerkSecondary(isCardAction: true))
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
                    .font(ClerkDesign.Typography.cardMeta)
                    .foregroundStyle(.secondary)
            } else if record.status == .cancelled {
                Button("重试") {
                    Task { await viewModel.reprocessRecording(id: record.id, forceFresh: false) }
                }
                .buttonStyle(.clerkPrimary(isCardAction: true))

                moreActionsMenu(
                    record: record,
                    displayName: displayName,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery,
                    isRunning: isRunning
                )
            } else if record.status == .failed {
                Button("重试") {
                    Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                }
                .buttonStyle(.clerkPrimary(isCardAction: true))

                if showDeliveryButton {
                    pushControlButton(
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
                if summaryPath != nil || dialoguePath != nil {
                    Button("查看纪要") {
                        viewModel.previewRecording(record, preferredTab: summaryPath != nil ? .summary : .dialogue)
                    }
                    .buttonStyle(.clerkSecondary(isCardAction: true))
                }

                pushControlButton(
                    record: record,
                    deliveries: deliveries,
                    pushDocURL: pushDocURL,
                    hasFailedDelivery: hasFailedDelivery
                )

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
                .buttonStyle(.clerkPrimary(isCardAction: true))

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

    private func pushControlButton(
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
                Text("推送")
                if hasFailedDelivery {
                    Circle()
                        .fill(errorForegroundColor)
                        .frame(width: 6, height: 6)
                }
            }
        }
        .buttonStyle(.clerkSecondary(isCardAction: true))
        .popover(isPresented: deliveryPopoverBinding(for: record.id), arrowEdge: .bottom) {
            pushControlPopover(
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
        MoreActionsMenuTrigger {
            recordingMenuItems(
                record: record,
                displayName: displayName,
                pushDocURL: pushDocURL,
                hasFailedDelivery: hasFailedDelivery,
                isRunning: isRunning,
                isContextMenu: false
            )
        }
    }

    private struct MoreActionsMenuTrigger<MenuContent: View>: View {
        @ViewBuilder let content: () -> MenuContent
        @Environment(\.colorScheme) private var colorScheme
        @State private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: ClerkDesign.Radius.cardAction, style: .continuous)
            ZStack {
                shape
                    .fill(
                        isHovered
                            ? ClerkDesign.Surface.cardActionHoverFill(for: colorScheme)
                            : ClerkDesign.Surface.cardActionFill(for: colorScheme)
                    )
                    .overlay(
                        shape.stroke(
                            isHovered
                                ? Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.22)
                                : ClerkDesign.Surface.cardActionBorder(for: colorScheme),
                            lineWidth: 0.75
                        )
                    )

                Image(systemName: "ellipsis")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                    .allowsHitTesting(false)

                Menu {
                    content()
                } label: {
                    Text("   ")
                        .foregroundStyle(.clear)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 34, height: ClerkDesign.Spacing.cardActionHeight)
            }
            .frame(width: 34, height: ClerkDesign.Spacing.cardActionHeight)
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .pointingHandCursor()
            .help("更多操作")
            .accessibilityLabel("更多操作")
        }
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
            if isContextMenu {
                let isThisPlaying = viewModel.audioPlayer.activeRecordingID == record.id && viewModel.audioPlayer.isPlaying
                Button(isThisPlaying ? "暂停" : "试听") {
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
                } else if record.status == .done && (summaryPath != nil || dialoguePath != nil) {
                    Button("查看纪要") {
                        viewModel.previewRecording(record, preferredTab: summaryPath != nil ? .summary : .dialogue)
                    }
                }
                Divider()
            }
            if record.status != .ignoredExisting {
                Button("在「录音纪要」中定位") {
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
                Button("打开工作目录") {
                    viewModel.openWorkspaceDirectory(for: record)
                }
            }
        } else if record.status == .failed {
            if isContextMenu {
                Button("重试") {
                    Task { await viewModel.retryFailedDeliveries(recordingID: record.id) }
                }
                Divider()
            }

            let hasDocItems = (summaryPath != nil) || (dialoguePath != nil)
            if summaryPath != nil {
                Button("查看纪要") {
                    viewModel.previewRecording(record, preferredTab: .summary)
                }
            }
            if dialoguePath != nil {
                Button("查看对话实录") {
                    viewModel.previewRecording(record, preferredTab: .dialogue)
                }
            }
            if hasDocItems {
                Button("用外部应用打开") {
                    viewModel.openDefaultExternalMarkdown(for: record)
                }
                Divider()
            }

            if let transcriptPath = record.transcriptJSONPath,
               FileManager.default.fileExists(atPath: transcriptPath) {
                Button("重新生成纪要") {
                    handleResummarizeRequest(for: record)
                }
            }
            Button("重新转写并整理") {
                pendingReprocessRecord = record
            }
            if workspaceURL != nil {
                Button("打开工作目录") {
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
            if isContextMenu, summaryPath != nil || dialoguePath != nil {
                Button("查看纪要") {
                    viewModel.previewRecording(record, preferredTab: summaryPath != nil ? .summary : .dialogue)
                }
            }

            let showDialogueItem = (summaryPath != nil) && (dialoguePath != nil)
            let hasAnyLocalDoc = (summaryPath != nil) || (dialoguePath != nil)
            let hasDocItems = showDialogueItem || hasAnyLocalDoc
            if showDialogueItem {
                Button("查看对话实录") {
                    viewModel.previewRecording(record, preferredTab: .dialogue)
                }
            }
            if hasAnyLocalDoc {
                Button("用外部应用打开") {
                    viewModel.openDefaultExternalMarkdown(for: record)
                }
            }
            if hasDocItems {
                Divider()
            }

            if let transcriptPath = record.transcriptJSONPath,
               FileManager.default.fileExists(atPath: transcriptPath) {
                Button("重新生成纪要") {
                    handleResummarizeRequest(for: record)
                }
            }
            Button("重新转写并整理") {
                pendingReprocessRecord = record
            }
            if workspaceURL != nil {
                Button("打开工作目录") {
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
                Button("打开工作目录") {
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
