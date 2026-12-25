import ClerkCore
import Foundation
import IOKit.pwr_mgt
import Testing
@testable import ClerkMacPlatform

private final class MockPowerAssertionBackend: @unchecked Sendable, PowerAssertionBackend {
    private let lock = NSLock()
    private var nextID: IOPMAssertionID = 100
    private(set) var createCount = 0
    private(set) var releaseCount = 0
    private(set) var activeIDs: Set<IOPMAssertionID> = []

    func createAssertion(name: String) -> IOPMAssertionID? {
        lock.withLock {
            createCount += 1
            nextID += 1
            activeIDs.insert(nextID)
            return nextID
        }
    }

    func releaseAssertion(_ id: IOPMAssertionID) {
        lock.withLock {
            releaseCount += 1
            activeIDs.remove(id)
        }
    }
}

private actor Counter {
    var value = 0
    func increment() { value += 1 }
}

@Suite("PowerAssertionManager Tests")
struct PowerAssertionManagerTests {
    @Test("powerSavingWakeRescan holds assertion only during active jobs")
    func powerSavingHoldsOnlyDuringJobs() async {
        let backend = MockPowerAssertionBackend()
        let manager = PowerAssertionManager(mode: .powerSavingWakeRescan, backend: backend)

        await manager.start()
        #expect(await manager.isHoldingAssertion == false)
        #expect(backend.createCount == 0)

        await manager.beginJob()
        #expect(await manager.isHoldingAssertion == true)
        #expect(backend.createCount == 1)

        await manager.beginJob()
        #expect(await manager.activeJobCount == 2)
        #expect(backend.createCount == 1)

        await manager.endJob()
        #expect(await manager.activeJobCount == 1)
        #expect(await manager.isHoldingAssertion == true)
        #expect(backend.releaseCount == 0)

        await manager.endJob()
        #expect(await manager.activeJobCount == 0)
        #expect(await manager.isHoldingAssertion == false)
        #expect(backend.releaseCount == 1)

        await manager.stop()
    }

    @Test("realtimeAlwaysOn holds assertion continuously and mode switch reconciles")
    func realtimeAlwaysOnAndModeSwitching() async {
        let backend = MockPowerAssertionBackend()
        let manager = PowerAssertionManager(mode: .realtimeAlwaysOn, backend: backend)

        await manager.start()
        #expect(await manager.isHoldingAssertion == true)
        #expect(backend.createCount == 1)

        await manager.beginJob()
        await manager.endJob()
        #expect(await manager.isHoldingAssertion == true)
        #expect(backend.releaseCount == 0)

        await manager.setMode(.powerSavingWakeRescan)
        #expect(await manager.isHoldingAssertion == false)
        #expect(backend.releaseCount == 1)

        await manager.setMode(.realtimeAlwaysOn)
        #expect(await manager.isHoldingAssertion == true)
        #expect(backend.createCount == 2)

        await manager.stop()
        #expect(await manager.isHoldingAssertion == false)
        #expect(backend.releaseCount == 2)
    }

    @Test("Wake notification triggers rescan callback")
    func wakeTriggersRescanCallback() async {
        let backend = MockPowerAssertionBackend()
        let counter = Counter()
        let manager = PowerAssertionManager(mode: .powerSavingWakeRescan, backend: backend)

        await manager.start {
            await counter.increment()
        }

        await manager.handleWakeNotification()
        #expect(await counter.value == 1)

        await manager.stop()
    }
}
