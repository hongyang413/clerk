import Foundation
import Testing
@testable import ClerkCore

@Suite("SQLiteStateStore Tests")
struct SQLiteStateStoreTests {
    private func makeTempDB() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk-db-test-\(UUID().uuidString).sqlite")
    }

    @Test("Baseline ignored_existing and deduplication")
    func baselineAndDedup() async throws {
        let dbURL = makeTempDB()
        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
        }

        let store = try SQLiteStateStore(databaseURL: dbURL)
        #expect(try await store.hasInitializedBaseline() == false)

        let oldAudio1 = DiscoveredAudio(
            sourceID: "vm-1",
            fileURL: URL(fileURLWithPath: "/tmp/a.m4a"),
            title: "Old 1",
            recordedAt: Date(timeIntervalSince1970: 1000),
            contentHash: "hash1"
        )
        let deletedAudio = DiscoveredAudio(
            sourceID: "vm-del",
            fileURL: URL(fileURLWithPath: "/tmp/del.m4a"),
            title: "Deleted",
            recordedAt: Date(timeIntervalSince1970: 1100),
            contentHash: "hash_del",
            isDeleted: true
        )

        let inserted = try await store.recordBaselineIgnored([oldAudio1, deletedAudio])
        try await store.markBaselineInitialized()

        #expect(inserted == 1)
        #expect(try await store.hasInitializedBaseline() == true)

        let ignoredList = try await store.listRecordings(statuses: [.ignoredExisting])
        #expect(ignoredList.count == 1)
        #expect(ignoredList[0].sourceID == "vm-1")

        // Duplicate (source_path, content_hash) should not insert new record
        let dupResult = try await store.registerDiscovered(oldAudio1, reprocessOnHashChange: false)
        #expect(dupResult.isNew == false)
        #expect(dupResult.record.status == .ignoredExisting)

        // Same path with different hash: ignored when reprocessOnHashChange == false, new when true
        let editedAudio = DiscoveredAudio(
            sourceID: "vm-1",
            fileURL: URL(fileURLWithPath: "/tmp/a.m4a"),
            title: "Old 1 Edited",
            recordedAt: Date(timeIntervalSince1970: 1000),
            contentHash: "hash1_v2"
        )
        let skipEdit = try await store.registerDiscovered(editedAudio, reprocessOnHashChange: false)
        #expect(skipEdit.isNew == false)

        let allowEdit = try await store.registerDiscovered(editedAudio, reprocessOnHashChange: true)
        #expect(allowEdit.isNew == true)
        #expect(allowEdit.record.status == .discovered)

        // Manual re-queue of ignored_existing
        let requeued = try await store.requeueRecording(id: ignoredList[0].id)
        #expect(requeued.status == .queued)
    }

    @Test("Deliveries per-channel state and recovery")
    func deliveriesAndRecovery() async throws {
        let dbURL = makeTempDB()
        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
        }

        let store = try SQLiteStateStore(databaseURL: dbURL)
        let audio = DiscoveredAudio(
            sourceID: "vm-2",
            fileURL: URL(fileURLWithPath: "/tmp/b.m4a"),
            title: "Meeting",
            recordedAt: Date(),
            contentHash: "hash2"
        )
        let (rec, isNew) = try await store.registerDiscovered(audio)
        #expect(isNew == true)

        try await store.updateStatus(recordingID: rec.id, status: .transcribing, incrementAttempt: true)
        let recovered = try await store.recoverInFlightRecordings()
        #expect(recovered.count == 1)
        #expect(recovered[0].status == .queued)
        #expect(recovered[0].attemptCount == 1)

        _ = try await store.upsertDelivery(
            recordingID: rec.id,
            channelType: .archive,
            channelID: "local_markdown",
            status: .success,
            externalURL: "/tmp/Meeting.md",
            incrementAttempt: true
        )
        _ = try await store.upsertDelivery(
            recordingID: rec.id,
            channelType: .archive,
            channelID: "feishu_doc",
            status: .failed,
            lastError: "Network timeout",
            incrementAttempt: true
        )

        let deliveries = try await store.deliveries(forRecordingID: rec.id)
        #expect(deliveries.count == 2)
        #expect(deliveries.first(where: { $0.channelID == "local_markdown" })?.status == .success)
        #expect(deliveries.first(where: { $0.channelID == "feishu_doc" })?.attemptCount == 1)

        // Retry feishu_doc
        let retried = try await store.upsertDelivery(
            recordingID: rec.id,
            channelType: .archive,
            channelID: "feishu_doc",
            status: .success,
            externalID: "doc_123",
            externalURL: "https://feishu.cn/docx/doc_123",
            lastError: nil,
            incrementAttempt: true
        )
        #expect(retried.status == .success)
        #expect(retried.attemptCount == 2)
        #expect(retried.externalID == "doc_123")
    }

    @Test("Reset to unprocessed, hide from library, and restore hidden recordings")
    func resetHideAndRestoreRecordings() async throws {
        let dbURL = makeTempDB()
        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
        }

        let store = try SQLiteStateStore(databaseURL: dbURL)
        let audio = DiscoveredAudio(
            sourceID: "vm-reset",
            fileURL: URL(fileURLWithPath: "/tmp/reset-test.m4a"),
            title: "Sync Meeting",
            recordedAt: Date(),
            contentHash: "hash_reset"
        )
        let (rec, isNew) = try await store.registerDiscovered(audio)
        #expect(isNew == true)

        try await store.updateStatus(recordingID: rec.id, status: .done, incrementAttempt: true)
        try await store.updateMetadata(
            recordingID: rec.id,
            summaryTitle: "同步会议纪要",
            transcriptJSONPath: "/tmp/t.json",
            artifactJSONPath: "/tmp/a.json",
            localMarkdownPath: "/tmp/m.md"
        )
        #expect(try await store.recording(id: rec.id)?.summaryTitle == "同步会议纪要")
        _ = try await store.upsertDelivery(
            recordingID: rec.id,
            channelType: .archive,
            channelID: "local_markdown",
            status: .success,
            externalURL: "/tmp/m.md",
            incrementAttempt: true
        )

        let reset = try await store.resetRecordingToUnprocessed(id: rec.id)
        #expect(reset.status == .ignoredExisting)
        #expect(reset.attemptCount == 0)
        #expect(reset.summaryTitle == nil)
        #expect(reset.transcriptJSONPath == nil)
        #expect(reset.artifactJSONPath == nil)
        #expect(reset.localMarkdownPath == nil)
        #expect((try await store.deliveries(forRecordingID: rec.id)).isEmpty)
        let rediscoverAfterReset = try await store.registerDiscovered(audio, reprocessOnHashChange: false)
        #expect(rediscoverAfterReset.isNew == false)

        let hidden = try await store.hideRecording(id: rec.id)
        #expect(hidden.status == .hidden)
        #expect((try await store.deliveries(forRecordingID: rec.id)).isEmpty)
        let rediscoverAfterHide = try await store.registerDiscovered(audio, reprocessOnHashChange: false)
        #expect(rediscoverAfterHide.isNew == false)

        let nonMatchingRestore = try await store.restoreHiddenRecordings(matchingPaths: ["/tmp/other.m4a"])
        #expect(nonMatchingRestore == 0)
        #expect(try await store.recording(id: rec.id)?.status == .hidden)

        let matchingRestore = try await store.restoreHiddenRecordings(matchingPaths: [audio.fileURL.path])
        #expect(matchingRestore == 1)
        #expect(try await store.recording(id: rec.id)?.status == .ignoredExisting)
    }
}
