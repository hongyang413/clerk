import AppKit
import ClerkCore
import Foundation
import IOKit.pwr_mgt

public protocol PowerAssertionBackend: Sendable {
    func createAssertion(name: String) -> IOPMAssertionID?
    func releaseAssertion(_ id: IOPMAssertionID)
}

public struct IOKitPowerAssertionBackend: PowerAssertionBackend {
    public init() {}

    public func createAssertion(name: String) -> IOPMAssertionID? {
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &assertionID
        )
        return result == kIOReturnSuccess ? assertionID : nil
    }

    public func releaseAssertion(_ id: IOPMAssertionID) {
        IOPMAssertionRelease(id)
    }
}

/// Manages dual-mode sleep prevention (`realtimeAlwaysOn` vs `powerSavingWakeRescan`)
/// and observes macOS wake notifications to trigger rescan callbacks.
public actor PowerAssertionManager {
    public private(set) var mode: PowerMode
    public private(set) var activeJobCount: Int = 0
    public private(set) var isStarted: Bool = false

    public var isHoldingAssertion: Bool {
        currentAssertionID != nil
    }

    private let assertionName: String
    private let backend: any PowerAssertionBackend
    private var currentAssertionID: IOPMAssertionID?
    private var onWakeRescan: (@Sendable () async -> Void)?
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []

    public init(
        mode: PowerMode = .powerSavingWakeRescan,
        assertionName: String = "Clerk Audio Processing",
        backend: any PowerAssertionBackend = IOKitPowerAssertionBackend(),
        onWakeRescan: (@Sendable () async -> Void)? = nil
    ) {
        self.mode = mode
        self.assertionName = assertionName
        self.backend = backend
        self.onWakeRescan = onWakeRescan
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers {
            center.removeObserver(observer)
        }
    }

    public func start(onWakeRescan: (@Sendable () async -> Void)? = nil) {
        if let onWakeRescan {
            self.onWakeRescan = onWakeRescan
        }
        isStarted = true
        registerWakeObserversIfNeeded()
        reconcileAssertion()
    }

    public func stop() {
        isStarted = false
        removeWakeObservers()
        releaseCurrentAssertion()
    }

    public func setMode(_ newMode: PowerMode) {
        mode = newMode
        reconcileAssertion()
    }

    public func setOnWakeRescan(_ handler: (@Sendable () async -> Void)?) {
        onWakeRescan = handler
    }

    public func beginJob() {
        activeJobCount += 1
        reconcileAssertion()
    }

    public func endJob() {
        activeJobCount = max(0, activeJobCount - 1)
        reconcileAssertion()
    }

    public func setActiveJobCount(_ count: Int) {
        activeJobCount = max(0, count)
        reconcileAssertion()
    }

    public func handleWakeNotification() async {
        await onWakeRescan?()
    }

    private func reconcileAssertion() {
        let shouldHold: Bool
        switch mode {
        case .realtimeAlwaysOn:
            shouldHold = isStarted || activeJobCount > 0
        case .powerSavingWakeRescan:
            shouldHold = activeJobCount > 0
        }

        if shouldHold {
            if currentAssertionID == nil {
                currentAssertionID = backend.createAssertion(name: assertionName)
            }
        } else {
            releaseCurrentAssertion()
        }
    }

    private func releaseCurrentAssertion() {
        if let id = currentAssertionID {
            backend.releaseAssertion(id)
            currentAssertionID = nil
        }
    }

    private func registerWakeObserversIfNeeded() {
        guard wakeObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { [weak self] in
                    await self?.handleWakeNotification()
                }
            }
            wakeObservers.append(token)
        }
    }

    private func removeWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers {
            center.removeObserver(observer)
        }
        wakeObservers.removeAll()
    }
}
