import AppKit
import Observation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let viewModel = AppViewModel()
    private let previewWindowManager = MarkdownPreviewWindowManager()

    private var statusItem: NSStatusItem?
    private var statusPopover: NSPopover?
    private var mainWindow: NSWindow?
    private var lastForegroundRescanAt: Date = .distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconProvider.applyRuntimeIconIfNeeded()
        setupPreviewWindowWiring()
        setupStatusItem()
        setupMainWindow()
        startStatusObservation()

        showMainWindow()
        Task {
            await viewModel.bootstrapIfNeeded()
        }
    }

    private func setupPreviewWindowWiring() {
        previewWindowManager.onVisibilityChanged = { [weak self] in
            self?.syncActivationPolicy()
        }
        viewModel.onOpenMarkdownPreview = { [weak self] record, preferredTab in
            guard let self else { return }
            self.closeStatusPopover()
            NSApp.setActivationPolicy(.regular)
            if let icon = AppIconProvider.loadNSImage() {
                NSApp.applicationIconImage = icon
            }
            self.previewWindowManager.openPreview(
                for: record,
                preferredTab: preferredTab,
                viewModel: self.viewModel
            )
            NSApp.activate(ignoringOtherApps: true)
        }
        viewModel.onRecordingsDeleted = { [weak self] ids in
            self?.previewWindowManager.closePreview(for: ids)
        }
    }

    private func syncActivationPolicy() {
        let shouldShowInDock = (mainWindow?.isVisible == true) || previewWindowManager.hasVisibleWindows
        NSApp.setActivationPolicy(shouldShowInDock ? .regular : .accessory)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        let now = Date()
        guard now.timeIntervalSince(lastForegroundRescanAt) >= 5.0 else { return }
        lastForegroundRescanAt = now
        Task {
            await viewModel.handleForegroundRescan()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task { await viewModel.flushAutoSave() }
        hideMainWindow()
        return false
    }

    // MARK: - Window Management

    func toggleMainWindow() {
        if let window = mainWindow,
           window.isVisible,
           NSApp.isActive,
           !window.isMiniaturized {
            NSApp.keyWindow?.makeFirstResponder(nil)
            Task { await viewModel.flushAutoSave() }
            hideMainWindow()
        } else {
            showMainWindow()
        }
    }

    func showMainWindow() {
        closeStatusPopover()
        NSApp.setActivationPolicy(.regular)
        if let icon = AppIconProvider.loadNSImage() {
            NSApp.applicationIconImage = icon
        }
        if let window = mainWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func hideMainWindow() {
        mainWindow?.orderOut(nil)
        syncActivationPolicy()
    }

    func openSettingsInMainWindow() {
        if !viewModel.needsOnboarding {
            NSApp.keyWindow?.makeFirstResponder(nil)
            viewModel.selectedSection = .general
        }
        showMainWindow()
    }

    func saveCurrentSettings() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            await viewModel.flushAutoSave()
        }
    }

    func quitApp() {
        closeStatusPopover()
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            await viewModel.flushAutoSave()
            await viewModel.shutdown()
            NSApp.terminate(nil)
        }
    }

    // MARK: - Status Item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        setupStatusPopover()
        syncStatusItemAppearance()
    }

    private func setupStatusPopover() {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: StatusBarPopoverView(
                viewModel: viewModel,
                onOpenMainWindow: { [weak self] in
                    self?.showMainWindow()
                },
                onClosePopover: { [weak self] in
                    self?.closeStatusPopover()
                },
                onQuit: { [weak self] in
                    self?.quitApp()
                }
            )
        )
        statusPopover = popover
    }

    private func toggleStatusPopover() {
        guard let popover = statusPopover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func closeStatusPopover() {
        if let popover = statusPopover, popover.isShown {
            popover.performClose(nil)
        }
    }

    @objc
    private func handleStatusItemClick(_ sender: AnyObject?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            closeStatusPopover()
            showContextMenu()
        } else {
            toggleStatusPopover()
        }
    }

    private func showContextMenu() {
        guard let statusItem, let button = statusItem.button else { return }

        let menu = NSMenu()
        let statusTitle: String
        if let progress = viewModel.activeProgress {
            let pct = Int((min(max(progress.stageProgress, 0), 1) * 100).rounded())
            statusTitle = "状态：\(RecordingDisplay.stageLabel(for: progress.status)) \(pct)%"
        } else {
            statusTitle = "状态：\(viewModel.appStatus.label)"
        }
        let statusMenuItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        let isVisible = mainWindow?.isVisible == true && NSApp.isActive && mainWindow?.isMiniaturized == false
        let toggleItem = NSMenuItem(
            title: isVisible ? "收起主窗口" : "打开 Clerk",
            action: #selector(menuToggleMainWindow),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        if !viewModel.needsOnboarding {
            let pauseItem = NSMenuItem(
                title: viewModel.isPaused ? "恢复同步" : "暂停同步",
                action: #selector(menuTogglePauseWatching),
                keyEquivalent: ""
            )
            pauseItem.target = self
            pauseItem.isEnabled = viewModel.hasFullDiskAccess
            menu.addItem(pauseItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 Clerk",
            action: #selector(menuQuitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc
    private func menuToggleMainWindow() {
        toggleMainWindow()
    }

    @objc
    private func menuTogglePauseWatching() {
        Task {
            await viewModel.togglePauseWatching()
        }
    }

    @objc
    private func menuQuitApp() {
        quitApp()
    }

    private func setupMainWindow() {
        let rootView = MainRootView(viewModel: viewModel)
        let hostingController = NSHostingController(rootView: rootView)

        let window = NSWindow(contentViewController: hostingController)
        window.title = "Clerk"
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(ClerkDesign.Window.defaultSize)
        window.minSize = ClerkDesign.Window.minSize
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("ClerkMainWindow")
        migrateMainWindowSizeIfNeeded(window)
        window.delegate = self

        mainWindow = window
    }

    private func migrateMainWindowSizeIfNeeded(_ window: NSWindow) {
        let migrationKey = "ClerkMainWindowSizeMigratedV106"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migrationKey) else { return }

        let target = ClerkDesign.Window.defaultSize
        let current = window.contentLayoutRect.size
        if current.width < target.width || current.height < target.height {
            var desiredWidth = max(current.width, target.width)
            var desiredHeight = max(current.height, target.height)
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                desiredWidth = min(desiredWidth, max(ClerkDesign.Window.minSize.width, visible.width - 24))
                desiredHeight = min(desiredHeight, max(ClerkDesign.Window.minSize.height, visible.height - 24))
            }
            window.setContentSize(NSSize(width: desiredWidth, height: desiredHeight))
            window.center()
        }
        defaults.set(true, forKey: migrationKey)
    }

    private func startStatusObservation() {
        withObservationTracking {
            _ = viewModel.appStatus
            _ = viewModel.activeProgress
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncStatusItemAppearance()
                self?.startStatusObservation()
            }
        }
    }

    private func syncStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let symbolName = viewModel.appStatus.sfSymbolName
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Clerk")
        image?.isTemplate = true
        button.image = image

        if let progress = viewModel.activeProgress {
            let pct = Int((min(max(progress.stageProgress, 0), 1) * 100).rounded())
            button.toolTip = "Clerk - \(progress.title) (\(RecordingDisplay.stageLabel(for: progress.status)) \(pct)%)"
        } else {
            button.toolTip = "Clerk - \(viewModel.appStatus.label)"
        }
    }
}
