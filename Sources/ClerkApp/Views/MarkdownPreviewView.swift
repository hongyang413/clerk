import AppKit
import ClerkCore
import Observation
import SwiftUI

@MainActor
@Observable
final class MarkdownPreviewWindowState {
    let recordingID: String
    var requestedTab: MarkdownPreviewTab?
    var requestToken: UUID = UUID()

    // Actions triggered by window-scoped keyboard monitor
    var toggleFindAction: (() -> Void)?
    var zoomInAction: (() -> Void)?
    var zoomOutAction: (() -> Void)?
    var resetZoomAction: (() -> Void)?
    var copyMarkdownSourceAction: (() -> Void)?
    var handleEscapeAction: (() -> Bool)?

    init(recordingID: String, initialTab: MarkdownPreviewTab?) {
        self.recordingID = recordingID
        self.requestedTab = initialTab
    }

    func requestTab(_ tab: MarkdownPreviewTab) {
        requestedTab = tab
        requestToken = UUID()
    }
}

struct MarkdownPreviewView: View {
    private static let fontScaleDefaultsKey = "clerk.markdownPreview.fontScale"
    private static let minFontScale: Double = 0.85
    private static let maxFontScale: Double = 1.40
    private static let fontScaleStep: Double = 0.10

    @Bindable var viewModel: AppViewModel
    let windowState: MarkdownPreviewWindowState
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeTab: MarkdownPreviewTab = .summary
    @State private var markdownText: String = ""
    @State private var renderedHTML: String = ""
    @State private var contentRevision: String = ""
    @State private var lastLoadedFilePath: String?
    @State private var lastModifiedDate: Date?

    @State private var webController = MarkdownWebViewController()
    @State private var fontScale: Double = MarkdownPreviewView.loadSavedFontScale()

    @State private var isFindBarVisible: Bool = false
    @State private var findQuery: String = ""
    @State private var findMatchCount: Int = 0
    @State private var findCurrentIndex: Int = 0
    @FocusState private var isFindFieldFocused: Bool

    @State private var didCopyRecently: Bool = false
    @State private var copyFeedbackTask: Task<Void, Never>?

    @State private var isSeekingSlider: Bool = false
    @State private var sliderPreviewValue: TimeInterval = 0

    private var record: RecordingRecord? {
        viewModel.allRecordings.first(where: { $0.id == windowState.recordingID })
    }

    private var summaryPath: String? {
        guard let record else { return nil }
        return viewModel.summaryMarkdownPath(for: record)
    }

    private var dialoguePath: String? {
        guard let record else { return nil }
        return viewModel.dialogueMarkdownPath(for: record)
    }

    private var availableTabs: [MarkdownPreviewTab] {
        var tabs: [MarkdownPreviewTab] = []
        if summaryPath != nil { tabs.append(.summary) }
        if dialoguePath != nil { tabs.append(.dialogue) }
        return tabs
    }

    private var activeFilePath: String? {
        switch activeTab {
        case .summary: return summaryPath ?? dialoguePath
        case .dialogue: return dialoguePath ?? summaryPath
        }
    }

    private var isAudioAvailable: Bool {
        guard let record else { return false }
        if FileManager.default.fileExists(atPath: record.sourcePath) {
            return true
        }
        if let fallback = viewModel.workspaceAudioFallbackURL(for: record),
           FileManager.default.fileExists(atPath: fallback.path) {
            return true
        }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            if isFindBarVisible {
                findBar
                Divider()
            }

            if let record {
                if activeFilePath != nil {
                    MarkdownWebView(
                        html: renderedHTML,
                        contentRevision: contentRevision,
                        fontScale: fontScale,
                        controller: webController,
                        onSeekAudio: { seconds in
                            handleSeekFromTimestamp(record: record, seconds: seconds)
                        },
                        onSwitchTab: { tab in
                            switchToTabIfAvailable(tab)
                        },
                        onFinishLoad: {
                            if isFindBarVisible && !findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                runFind(findQuery)
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView(
                        "文档文件不存在",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("本地 Markdown 文件可能已被移动或删除。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()
                miniAudioPlayerBar(record: record)
            } else {
                ContentUnavailableView(
                    "录音已不存在",
                    systemImage: "waveform.slash",
                    description: Text("该录音可能已被删除或重置。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(colorScheme == .dark ? Color(nsColor: .textBackgroundColor) : Color(nsColor: .textBackgroundColor))
        .onAppear {
            wireWindowActions()
            reconcileActiveTab(preferred: windowState.requestedTab)
            reloadDocumentIfNeeded(force: true)
        }
        .onChange(of: windowState.requestToken) { _, _ in
            if let requested = windowState.requestedTab {
                reconcileActiveTab(preferred: requested)
                reloadDocumentIfNeeded(force: false)
            }
        }
        .onChange(of: activeTab) { _, _ in
            reloadDocumentIfNeeded(force: true)
        }
        .onChange(of: record?.localMarkdownPath) { _, _ in
            reconcileActiveTab(preferred: activeTab)
            reloadDocumentIfNeeded(force: false)
        }
        .onChange(of: record?.updatedAt) { _, _ in
            reconcileActiveTab(preferred: activeTab)
            reloadDocumentIfNeeded(force: false)
        }
        .onChange(of: record?.status) { _, _ in
            reconcileActiveTab(preferred: activeTab)
            reloadDocumentIfNeeded(force: false)
        }
        .onChange(of: findQuery) { _, newValue in
            runFind(newValue)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let keyWindow = notification.object as? NSWindow,
                  keyWindow.identifier?.rawValue == Self.windowIdentifier(for: windowState.recordingID) else {
                return
            }
            reconcileActiveTab(preferred: activeTab)
            reloadDocumentIfNeeded(force: false)
        }
        .onDisappear {
            copyFeedbackTask?.cancel()
        }
    }

    static func windowIdentifier(for recordingID: String) -> String {
        "clerk.markdownPreview.\(recordingID)"
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            if availableTabs.count > 1 {
                ClerkSegmentedControl(
                    selection: $activeTab,
                    options: availableTabs,
                    title: { $0.rawValue }
                )
            } else if let soleTab = availableTabs.first {
                Text(soleTab.rawValue)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.primary.opacity(0.05))
                    )
            }

            Spacer(minLength: 8)

            // Search toggle (⌘F)
            Button {
                toggleFindBar()
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.clerkSecondary(isIconOnly: true, isActive: isFindBarVisible))
            .controlSize(.small)
            .help("页内搜索 (⌘F)")
            .accessibilityLabel("页内搜索")

            // Font size controls (⌘- / ⌘+ / ⌘0)
            HStack(spacing: 2) {
                Button {
                    adjustFontScale(by: -Self.fontScaleStep)
                } label: {
                    Text("A-")
                        .font(.system(size: 11, weight: .medium))
                        .frame(minWidth: 22)
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .disabled(fontScale <= Self.minFontScale + 0.001)
                .help("缩小字号 (⌘-)")

                Button {
                    adjustFontScale(by: Self.fontScaleStep)
                } label: {
                    Text("A+")
                        .font(.system(size: 11, weight: .medium))
                        .frame(minWidth: 22)
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .disabled(fontScale >= Self.maxFontScale - 0.001)
                .help("放大字号 (⌘+)")
            }

            // Compound Copy Button (Default = Rich Text, Dropdown = Rich Text / Markdown Source)
            compoundCopyControl

            // External Open Button
            Button {
                openCurrentFileExternally()
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.clerkSecondary(isIconOnly: true))
            .controlSize(.small)
            .disabled(activeFilePath == nil)
            .help("用外部应用打开")
            .accessibilityLabel("用外部应用打开")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private var compoundCopyControl: some View {
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        let borderColor = didCopyRecently
            ? Color.green.opacity(0.45)
            : Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
        let fillColor = didCopyRecently
            ? Color.green.opacity(colorScheme == .dark ? 0.20 : 0.12)
            : (colorScheme == .dark ? Color.white.opacity(0.08) : Color(nsColor: .controlBackgroundColor))

        return HStack(spacing: 0) {
            Button {
                copyRichText()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: didCopyRecently ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                    Text(didCopyRecently ? "已复制" : "复制")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(didCopyRecently ? Color.green : Color.primary)
                .padding(.leading, 9)
                .padding(.trailing, 7)
                .frame(minHeight: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(markdownText.isEmpty)
            .help("复制富文本（粘贴到飞书/备忘录/邮件保留排版，微信为纯文本）")

            Divider()
                .frame(height: 13)
                .opacity(0.7)

            Menu {
                Button("复制富文本（粘贴带排版）") {
                    copyRichText()
                }
                Button("复制 Markdown 原文 (⇧⌘C)") {
                    copyMarkdownSource()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(didCopyRecently ? Color.green : Color.secondary)
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(markdownText.isEmpty)
            .help("选择复制格式")
        }
        .background(shape.fill(fillColor))
        .overlay(shape.stroke(borderColor, lineWidth: 0.75))
        .animation(.easeInOut(duration: 0.15), value: didCopyRecently)
    }

    // MARK: - Find Bar

    private var findBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                TextField("在当前文档中查找…", text: $findQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($isFindFieldFocused)
                    .onSubmit {
                        let isShift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                        stepFind(delta: isShift ? -1 : 1)
                    }

                if !findQuery.isEmpty {
                    Button {
                        findQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("清空")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12), lineWidth: 0.75)
            )

            Text(findMatchCount > 0 ? "\(findCurrentIndex) / \(findMatchCount)" : (findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "无结果"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 46, alignment: .trailing)

            HStack(spacing: 2) {
                Button {
                    stepFind(delta: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .disabled(findMatchCount == 0)
                .help("上一处 (⇧↩)")

                Button {
                    stepFind(delta: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true))
                .controlSize(.small)
                .disabled(findMatchCount == 0)
                .help("下一处 (↩)")
            }

            Button {
                closeFindBar()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(.clerkSubtleIcon)
            .frame(width: 22, height: 22)
            .help("关闭查找 (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.025))
    }

    // MARK: - Bottom Mini Audio Player

    private func miniAudioPlayerBar(record: RecordingRecord) -> some View {
        let player = viewModel.audioPlayer
        let isThisActive = player.activeRecordingID == record.id
        let isPlaying = isThisActive && player.isPlaying
        let errorMessage = isThisActive ? player.errorMessage : nil
        let totalDuration = max(
            isThisActive && player.duration > 0 ? player.duration : (record.durationSeconds ?? 0),
            0
        )
        let displayedTime = isSeekingSlider
            ? sliderPreviewValue
            : (isThisActive ? player.currentTime : 0)
        let unavailable = (errorMessage != nil) || !isAudioAvailable

        return HStack(spacing: 10) {
            if unavailable {
                Image(systemName: "speaker.slash")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)

                Text(errorMessage ?? "原音频文件不可用（可能已在语音备忘录中删除或尚未下载）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()
            } else {
                Button {
                    player.togglePlayback(
                        recordingID: record.id,
                        primaryPath: record.sourcePath,
                        fallbackURL: viewModel.workspaceAudioFallbackURL(for: record),
                        origin: .previewWindow(recordingID: record.id)
                    )
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.clerkSecondary(isIconOnly: true, isActive: isPlaying))
                .controlSize(.small)
                .help(isPlaying ? "暂停播放" : "播放录音")

                Text(RecordingDisplay.formatDuration(displayedTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: {
                            min(max(displayedTime, 0), max(totalDuration, 0.1))
                        },
                        set: { newValue in
                            if isSeekingSlider {
                                sliderPreviewValue = newValue
                            } else if isThisActive {
                                player.seek(to: newValue)
                            } else {
                                sliderPreviewValue = newValue
                            }
                        }
                    ),
                    in: 0 ... max(totalDuration, 0.1),
                    onEditingChanged: { editing in
                        isSeekingSlider = editing
                        if editing {
                            sliderPreviewValue = displayedTime
                        } else {
                            let target = sliderPreviewValue
                            if isThisActive {
                                player.seek(to: target)
                            } else {
                                player.seekAndPlay(
                                    recordingID: record.id,
                                    primaryPath: record.sourcePath,
                                    fallbackURL: viewModel.workspaceAudioFallbackURL(for: record),
                                    to: target,
                                    origin: .previewWindow(recordingID: record.id)
                                )
                            }
                        }
                    }
                )
                .controlSize(.small)
                .disabled(totalDuration <= 0.1)

                Text(RecordingDisplay.formatDuration(totalDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 38, alignment: .leading)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(.ultraThinMaterial)
    }

    // MARK: - Actions & Loading

    private func wireWindowActions() {
        windowState.toggleFindAction = {
            if isFindBarVisible {
                isFindFieldFocused = true
            } else {
                isFindBarVisible = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    isFindFieldFocused = true
                }
            }
        }
        windowState.zoomInAction = {
            adjustFontScale(by: Self.fontScaleStep)
        }
        windowState.zoomOutAction = {
            adjustFontScale(by: -Self.fontScaleStep)
        }
        windowState.resetZoomAction = {
            setFontScale(1.0)
        }
        windowState.copyMarkdownSourceAction = {
            copyMarkdownSource()
        }
        windowState.handleEscapeAction = {
            if isFindBarVisible {
                closeFindBar()
                return true
            }
            return false
        }
    }

    private func reconcileActiveTab(preferred: MarkdownPreviewTab?) {
        let tabs = availableTabs
        guard !tabs.isEmpty else { return }
        if let preferred, tabs.contains(preferred) {
            if activeTab != preferred {
                activeTab = preferred
            }
            return
        }
        if !tabs.contains(activeTab), let first = tabs.first {
            activeTab = first
        }
    }

    private func switchToTabIfAvailable(_ tab: MarkdownPreviewTab) {
        guard availableTabs.contains(tab) else { return }
        activeTab = tab
    }

    private func reloadDocumentIfNeeded(force: Bool) {
        guard let path = activeFilePath else {
            markdownText = ""
            renderedHTML = ""
            contentRevision = "empty:\(UUID().uuidString)"
            lastLoadedFilePath = nil
            lastModifiedDate = nil
            return
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modDate = attrs?[.modificationDate] as? Date

        if !force, lastLoadedFilePath == path, lastModifiedDate == modDate {
            return
        }

        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            markdownText = ""
            renderedHTML = ""
            contentRevision = "error:\(path):\(UUID().uuidString)"
            lastLoadedFilePath = path
            lastModifiedDate = modDate
            return
        }

        if !force, lastLoadedFilePath == path, markdownText == content {
            lastModifiedDate = modDate
            return
        }

        markdownText = content
        lastLoadedFilePath = path
        lastModifiedDate = modDate
        renderedHTML = MarkdownHTMLRenderer.renderPreviewHTML(markdown: content, fontScale: fontScale)
        contentRevision = "\(path)|\(modDate?.timeIntervalSince1970 ?? 0)|\(content.count)"
    }

    private func handleSeekFromTimestamp(record: RecordingRecord, seconds: TimeInterval) {
        viewModel.audioPlayer.seekAndPlay(
            recordingID: record.id,
            primaryPath: record.sourcePath,
            fallbackURL: viewModel.workspaceAudioFallbackURL(for: record),
            to: seconds,
            origin: .previewWindow(recordingID: record.id)
        )
    }

    private func openCurrentFileExternally() {
        guard let path = activeFilePath else { return }
        viewModel.openLocalMarkdown(path: path)
    }

    private func copyRichText() {
        guard !markdownText.isEmpty else { return }
        viewModel.copyRichMarkdownToClipboard(markdownText)
        flashCopiedFeedback()
    }

    private func copyMarkdownSource() {
        guard !markdownText.isEmpty else { return }
        viewModel.copyToClipboard(markdownText)
        flashCopiedFeedback()
    }

    private func flashCopiedFeedback() {
        copyFeedbackTask?.cancel()
        didCopyRecently = true
        copyFeedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            didCopyRecently = false
        }
    }

    private func toggleFindBar() {
        if isFindBarVisible {
            closeFindBar()
        } else {
            isFindBarVisible = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000)
                isFindFieldFocused = true
            }
        }
    }

    private func closeFindBar() {
        isFindBarVisible = false
        findQuery = ""
        findMatchCount = 0
        findCurrentIndex = 0
        webController.clearFind()
    }

    private func runFind(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            findMatchCount = 0
            findCurrentIndex = 0
            webController.clearFind()
            return
        }
        webController.find(trimmed) { total, current in
            findMatchCount = total
            findCurrentIndex = current
        }
    }

    private func stepFind(delta: Int) {
        guard findMatchCount > 0 else { return }
        webController.findStep(delta) { total, current in
            findMatchCount = total
            findCurrentIndex = current
        }
    }

    private func adjustFontScale(by delta: Double) {
        setFontScale(fontScale + delta)
    }

    private func setFontScale(_ value: Double) {
        let clamped = min(max((value * 100).rounded() / 100, Self.minFontScale), Self.maxFontScale)
        fontScale = clamped
        UserDefaults.standard.set(clamped, forKey: Self.fontScaleDefaultsKey)
    }

    private static func loadSavedFontScale() -> Double {
        let saved = UserDefaults.standard.double(forKey: fontScaleDefaultsKey)
        if saved <= 0 {
            return 1.0
        }
        return min(max(saved, minFontScale), maxFontScale)
    }
}
