import AppKit
import ClerkCore
import SwiftUI

@MainActor
final class MarkdownPreviewWindowManager: NSObject, NSWindowDelegate {
    private static let windowWidthDefaultsKey = "clerk.markdownPreview.windowWidth"
    private static let windowHeightDefaultsKey = "clerk.markdownPreview.windowHeight"
    private static let defaultSize = NSSize(width: 780, height: 700)
    private static let minSize = NSSize(width: 560, height: 440)

    private struct PreviewEntry {
        let recordingID: String
        let window: NSWindow
        let state: MarkdownPreviewWindowState
        weak var viewModel: AppViewModel?
    }

    private var entriesByRecordingID: [String: PreviewEntry] = [:]
    private var keyMonitor: Any?

    var onVisibilityChanged: (() -> Void)?

    var hasVisibleWindows: Bool {
        entriesByRecordingID.values.contains { $0.window.isVisible }
    }

    func openPreview(
        for record: RecordingRecord,
        preferredTab: MarkdownPreviewTab?,
        viewModel: AppViewModel
    ) {
        let title = displayTitle(for: record)
        let resolvedTab = resolveEffectiveTab(for: record, preferred: preferredTab, viewModel: viewModel)

        if let existing = entriesByRecordingID[record.id] {
            if let resolvedTab {
                existing.state.requestTab(resolvedTab)
            }
            existing.window.title = title
            if existing.window.isMiniaturized {
                existing.window.deminiaturize(nil)
            }
            existing.window.makeKeyAndOrderFront(nil)
            onVisibilityChanged?()
            return
        }

        let state = MarkdownPreviewWindowState(recordingID: record.id, initialTab: resolvedTab)
        let rootView = MarkdownPreviewView(viewModel: viewModel, windowState: state)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = title
        window.identifier = NSUserInterfaceItemIdentifier(MarkdownPreviewView.windowIdentifier(for: record.id))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.minSize = Self.minSize
        window.isReleasedWhenClosed = false
        window.delegate = self

        let size = Self.loadSavedWindowSize()
        window.setContentSize(size)
        positionNewWindow(window)

        entriesByRecordingID[record.id] = PreviewEntry(
            recordingID: record.id,
            window: window,
            state: state,
            viewModel: viewModel
        )

        installKeyMonitorIfNeeded()
        window.makeKeyAndOrderFront(nil)
        onVisibilityChanged?()
    }

    func closePreview(for recordingIDs: [String]) {
        for id in recordingIDs {
            if let entry = entriesByRecordingID[id] {
                entry.window.close()
            }
        }
    }

    func closeAllPreviews() {
        let windows = entriesByRecordingID.values.map(\.window)
        for window in windows {
            window.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow,
              let match = entriesByRecordingID.first(where: { $0.value.window === closedWindow }) else {
            return
        }
        let size = closedWindow.contentLayoutRect.size
        Self.saveWindowSize(size)
        entriesByRecordingID.removeValue(forKey: match.key)
        match.value.viewModel?.audioPlayer.stopIfPlaying(ids: [match.key])
        if entriesByRecordingID.isEmpty {
            removeKeyMonitor()
        }
        onVisibilityChanged?()
    }

    // MARK: - Helpers

    private func resolveEffectiveTab(
        for record: RecordingRecord,
        preferred: MarkdownPreviewTab?,
        viewModel: AppViewModel
    ) -> MarkdownPreviewTab? {
        let hasSummary = viewModel.summaryMarkdownPath(for: record) != nil
        let hasDialogue = viewModel.dialogueMarkdownPath(for: record) != nil
        if let preferred {
            if preferred == .summary && hasSummary { return .summary }
            if preferred == .dialogue && hasDialogue { return .dialogue }
        }
        if hasSummary { return .summary }
        if hasDialogue { return .dialogue }
        return nil
    }

    private func displayTitle(for record: RecordingRecord) -> String {
        if let summary = record.summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary
        }
        return record.title ?? URL(fileURLWithPath: record.sourcePath).deletingPathExtension().lastPathComponent
    }

    private func positionNewWindow(_ window: NSWindow) {
        let visibleCount = entriesByRecordingID.values.count
        if let anchor = entriesByRecordingID.values
            .map(\.window)
            .sorted(by: { $0.orderedIndex < $1.orderedIndex })
            .first {
            let origin = anchor.frame.origin
            window.setFrameOrigin(NSPoint(x: origin.x + 24, y: origin.y - 24))
            return
        }
        window.center()
        if visibleCount > 0 {
            let offset = CGFloat((visibleCount % 6) * 24)
            let origin = window.frame.origin
            window.setFrameOrigin(NSPoint(x: origin.x + offset, y: origin.y - offset))
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = event.window,
                  let entry = self.entriesByRecordingID.values.first(where: { $0.window === window }) else {
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Escape closes find bar first; otherwise closes the preview window
            if event.keyCode == 53 && flags.isEmpty {
                if entry.state.handleEscapeAction?() == true {
                    return nil
                }
                window.performClose(nil)
                return nil
            }

            // ⌘F: Find in document
            if flags == .command && key == "f" {
                entry.state.toggleFindAction?()
                return nil
            }

            // ⌘+ / ⌘=: Zoom in
            if (flags == .command && (key == "=" || key == "+"))
                || (flags == [.command, .shift] && (key == "=" || key == "+")) {
                entry.state.zoomInAction?()
                return nil
            }

            // ⌘-: Zoom out
            if flags == .command && key == "-" {
                entry.state.zoomOutAction?()
                return nil
            }

            // ⌘0: Reset zoom
            if flags == .command && key == "0" {
                entry.state.resetZoomAction?()
                return nil
            }

            // ⇧⌘C: Copy Markdown source (leaves plain ⌘C untouched for native WKWebView selection copy)
            if flags == [.command, .shift] && key == "c" {
                entry.state.copyMarkdownSourceAction?()
                return nil
            }

            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private static func loadSavedWindowSize() -> NSSize {
        let w = UserDefaults.standard.double(forKey: windowWidthDefaultsKey)
        let h = UserDefaults.standard.double(forKey: windowHeightDefaultsKey)
        guard w >= minSize.width, h >= minSize.height else {
            return defaultSize
        }
        return NSSize(width: w, height: h)
    }

    private static func saveWindowSize(_ size: NSSize) {
        guard size.width >= minSize.width, size.height >= minSize.height else { return }
        UserDefaults.standard.set(size.width, forKey: windowWidthDefaultsKey)
        UserDefaults.standard.set(size.height, forKey: windowHeightDefaultsKey)
    }
}
