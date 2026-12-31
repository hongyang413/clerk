import ClerkCore
import Foundation
import SQLite3
import Testing
@testable import ClerkMacPlatform

@Suite("VoiceMemosSource Tests")
struct VoiceMemosSourceTests {
    @Test("scanSnapshot combines .m4a files, CloudRecordingsDBReader metadata, and SHA-256 hash")
    func scanSnapshotCombinesMetadataAndHash() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let m4aURL = tempDir.appendingPathComponent("20261216 140000-ABC.m4a")
        try AudioTestHelper.writeSineWaveWAV(to: m4aURL, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)

        let dbURL = tempDir.appendingPathComponent("CloudRecordings.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        if let db {
            let sql = """
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY,
                ZPATH TEXT,
                ZUNIQUEID TEXT,
                ZCUSTOMLABEL TEXT,
                ZDATE REAL,
                ZEVICTIONDATE REAL
            );
            INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABEL, ZDATE, ZEVICTIONDATE)
            VALUES ('20261216 140000-ABC.m4a', 'ABC-123', 'Design Review', 790000000.0, NULL);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
            sqlite3_close(db)
        }

        let source = VoiceMemosSource(recordingsDirectory: tempDir, databaseURL: dbURL)
        let items = try await source.scanSnapshot()

        #expect(items.count == 1)
        #expect(items[0].sourceID == "ABC-123")
        #expect(items[0].title == "Design Review")
        #expect(items[0].isDeleted == false)
        #expect(items[0].contentHash.count == 64)
    }

    @Test("scanSnapshot skips zero-byte .m4a and resolves title from ZCUSTOMLABELFORSORTING")
    func scanSnapshotSkipsZeroByteAndUsesSortingTitle() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_sync_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let validURL = tempDir.appendingPathComponent("20261217 090000-DEADBEEF.m4a")
        try AudioTestHelper.writeSineWaveWAV(to: validURL, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)
        let emptyURL = tempDir.appendingPathComponent("20261217 090500-00000000.m4a")
        try Data().write(to: emptyURL)

        let dbURL = tempDir.appendingPathComponent("CloudRecordings.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        if let db {
            let sql = """
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY,
                ZPATH TEXT,
                ZUNIQUEID TEXT,
                ZCUSTOMLABEL TEXT,
                ZCUSTOMLABELFORSORTING TEXT,
                ZDATE REAL,
                ZEVICTIONDATE REAL
            );
            INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABEL, ZCUSTOMLABELFORSORTING, ZDATE, ZEVICTIONDATE)
            VALUES (NULL, 'DEADBEEF-1111-2222-3333-444455556666', '2026-12-17T01:00:00Z', '手机同步录音', 790000000.0, NULL);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
            sqlite3_close(db)
        }

        let source = VoiceMemosSource(recordingsDirectory: tempDir, databaseURL: dbURL)
        let items = try await source.scanSnapshot()

        #expect(items.count == 1)
        #expect(items[0].title == "手机同步录音")
        #expect(items[0].sourceID == "DEADBEEF-1111-2222-3333-444455556666")
    }

    @Test("scanSnapshot discovers .qta files and .composition directory bundles")
    func scanSnapshotDiscoversQTAAndCompositionBundles() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_formats_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let qtaURL = tempDir.appendingPathComponent("20261217 100000-QTA11111.qta")
        try AudioTestHelper.writeSineWaveWAV(to: qtaURL, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)

        let compositionDir = tempDir.appendingPathComponent("20261217 101500-COMP2222.composition", isDirectory: true)
        try FileManager.default.createDirectory(at: compositionDir, withIntermediateDirectories: true)
        let innerAudioURL = compositionDir.appendingPathComponent("layered.m4a")
        try AudioTestHelper.writeSineWaveWAV(to: innerAudioURL, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)

        let dbURL = tempDir.appendingPathComponent("CloudRecordings.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        if let db {
            let sql = """
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY,
                ZPATH TEXT,
                ZUNIQUEID TEXT,
                ZCUSTOMLABELFORSORTING TEXT,
                ZDATE REAL,
                ZEVICTIONDATE REAL
            );
            INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABELFORSORTING, ZDATE, ZEVICTIONDATE)
            VALUES
                ('20261217 100000-QTA11111.qta', 'QTA11111-0000-0000-0000-000000000001', '空间音频会议', 790000000.0, NULL),
                ('20261217 101500-COMP2222.composition', 'COMP2222-0000-0000-0000-000000000002', '多层人声录音', 790000100.0, NULL);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
            sqlite3_close(db)
        }

        let source = VoiceMemosSource(recordingsDirectory: tempDir, databaseURL: dbURL)
        let items = try await source.scanSnapshot()

        #expect(items.count == 2)
        #expect(items.contains(where: { $0.title == "空间音频会议" && $0.sourceID == "QTA11111-0000-0000-0000-000000000001" }))
        #expect(items.contains(where: { $0.title == "多层人声录音" && $0.sourceID == "COMP2222-0000-0000-0000-000000000002" }))
    }

    @Test("scanSnapshotWithReport detects cloudPending, subdirectory ZPATH, and skipped entries")
    func scanSnapshotWithReportDiagnostics() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_report_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let nestedDir = tempDir.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedAudio = nestedDir.appendingPathComponent("nested-clip.m4a")
        try AudioTestHelper.writeSineWaveWAV(to: nestedAudio, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)

        let zeroByteURL = tempDir.appendingPathComponent("empty.m4a")
        try Data().write(to: zeroByteURL)
        let unsupportedURL = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: unsupportedURL)

        let dbURL = tempDir.appendingPathComponent("CloudRecordings.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        if let db {
            let sql = """
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY,
                ZPATH TEXT,
                ZUNIQUEID TEXT,
                ZCUSTOMLABELFORSORTING TEXT,
                ZDATE REAL,
                ZEVICTIONDATE REAL
            );
            INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABELFORSORTING, ZDATE, ZEVICTIONDATE)
            VALUES
                ('Subfolder/nested-clip.m4a', 'NESTED-0001', '子目录录音', 790000000.0, NULL),
                (NULL, 'CLOUD-0002', '手机新录音未下载', 790000200.0, NULL);
            """
            sqlite3_exec(db, sql, nil, nil, nil)
            sqlite3_close(db)
        }

        let source = VoiceMemosSource(recordingsDirectory: tempDir, databaseURL: dbURL)
        let report = try await source.scanSnapshotWithReport()

        #expect(report.discovered.count == 1)
        #expect(report.discovered[0].title == "子目录录音")
        #expect(report.cloudPending.count == 1)
        #expect(report.cloudPending[0].title == "手机新录音未下载")
        #expect(report.cloudPending[0].uniqueID == "CLOUD-0002")
        #expect(report.skippedEntries.contains(where: { $0.filename == "empty.m4a" && $0.reason == "zero_bytes" }))
        #expect(report.skippedEntries.contains(where: { $0.filename == "notes.txt" && $0.reason == "unsupported_extension" }))
    }

    @Test func formattedRedactedDiagnosticLogStripsHomePathTitlesAndFilenames() {
        let now = Date(timeIntervalSince1970: 1_765_880_000)
        let home = "/Users/exampleuser"
        let audioURL = URL(fileURLWithPath: "\(home)/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings/SecretMeeting.m4a")
        let report = VoiceMemosScanReport(
            scannedAt: now,
            recordingsDirectoryPath: "\(home)/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings",
            totalDirectoryEntries: 2,
            totalDatabaseRecords: 2,
            activeDatabaseRecords: 2,
            discovered: [
                DiscoveredAudio(
                    sourceID: "UID-1",
                    fileURL: audioURL,
                    title: "机密客户访谈",
                    recordedAt: now,
                    contentHash: "hash",
                    isDeleted: false,
                    durationSeconds: 120
                ),
            ],
            cloudPending: [
                CloudPendingRecording(
                    id: "UID-2",
                    uniqueID: "UID-2",
                    title: "董事会纪要",
                    recordedAt: now,
                    durationSeconds: 300,
                    expectedPath: "20261225-Secret.m4a",
                    reason: "missing_local_audio"
                ),
            ],
            skippedEntries: [
                SkippedScanEntry(filename: "private-draft.tmp", pathExtension: "tmp", fileSize: 10, isDirectory: false, reason: "unsupported_extension"),
            ],
            directoryEntries: [
                DirectoryEntrySummary(name: "SecretMeeting.m4a", pathExtension: "m4a", fileSize: 4096, isDirectory: false, modifiedAt: now),
            ]
        )

        let redacted = report.formattedRedactedDiagnosticLog(homeDirectoryPath: home)
        #expect(redacted.contains("Directory: ~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings"))
        #expect(!redacted.contains("/Users/exampleuser"))
        #expect(!redacted.contains("机密客户访谈"))
        #expect(!redacted.contains("董事会纪要"))
        #expect(!redacted.contains("SecretMeeting.m4a"))
        #expect(!redacted.contains("private-draft.tmp"))
        #expect(!redacted.contains("20261225-Secret.m4a"))
        #expect(redacted.contains("<redacted.m4a>"))
        #expect(redacted.contains("<redacted.tmp>"))
        #expect(redacted.contains("<redacted len=6>"))
        #expect(redacted.contains("Discovered Audio Files: 1 (active: 1)"))
        #expect(redacted.contains("ext=tmp"))
    }

    @Test("startWatchingWithInitialReport returns initial scan report and primes knownByPath")
    func startWatchingWithInitialReportPrimesKnownByPath() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_watch_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let m4aURL = tempDir.appendingPathComponent("20261229 220000-WATCH1.m4a")
        try AudioTestHelper.writeSineWaveWAV(to: m4aURL, sampleRate: 16_000, channels: 1, durationSeconds: 0.2)

        let source = VoiceMemosSource(recordingsDirectory: tempDir, periodicRescanInterval: 60)
        actor EventRecorder {
            var events: [AudioSourceEvent] = []
            func append(_ event: AudioSourceEvent) {
                events.append(event)
            }
            func all() -> [AudioSourceEvent] {
                events
            }
        }
        let recorder = EventRecorder()
        let report = try await source.startWatchingWithInitialReport { event in
            Task { await recorder.append(event) }
        }
        defer {
            Task { await source.stopWatching() }
        }

        #expect(report != nil)
        #expect(report?.discovered.count == 1)
        #expect(report?.discovered.first?.fileURL.lastPathComponent == m4aURL.lastPathComponent)

        try await source.rescan()
        try? await Task.sleep(for: .milliseconds(50))
        let emittedEvents = await recorder.all()
        let discoveredEvents = emittedEvents.filter { event in
            if case .discovered = event { return true }
            return false
        }
        #expect(discoveredEvents.isEmpty)
        await source.stopWatching()
    }

    @Test("scanSnapshotWithReport reports directoryExists accurately")
    func scanSnapshotReportsDirectoryExists() async throws {
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_missing_\(UUID().uuidString)", isDirectory: true)
        let missingSource = VoiceMemosSource(recordingsDirectory: missingDir, periodicRescanInterval: 60)
        let missingReport = try await missingSource.scanSnapshotWithReport()
        #expect(missingReport.directoryExists == false)
        #expect(missingReport.discovered.isEmpty)
        #expect(missingReport.formattedDiagnosticLog().contains("Directory Exists: false"))
        #expect(missingReport.formattedRedactedDiagnosticLog().contains("Directory Exists: false"))

        let existingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_voicememos_exists_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: existingDir) }

        let existingSource = VoiceMemosSource(recordingsDirectory: existingDir, periodicRescanInterval: 60)
        let existingReport = try await existingSource.scanSnapshotWithReport()
        #expect(existingReport.directoryExists == true)
        #expect(existingReport.formattedDiagnosticLog().contains("Directory Exists: true"))
    }
}
