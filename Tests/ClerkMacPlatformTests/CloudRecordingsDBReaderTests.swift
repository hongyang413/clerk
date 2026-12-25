import Foundation
import SQLite3
import Testing
@testable import ClerkMacPlatform

@Suite("CloudRecordingsDBReader Tests")
struct CloudRecordingsDBReaderTests {
    private func makeTempDBURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud_recordings_\(UUID().uuidString).db")
    }

    private func executeSQL(_ db: OpaquePointer, sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if rc != SQLITE_OK {
            let msg = errorMessage.map { String(cString: $0) } ?? "SQLite error \(rc)"
            sqlite3_free(errorMessage)
            throw NSError(domain: "SQLiteTest", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    @Test("Reads custom label, encrypted title fallback, date, and filters deleted recordings")
    func readsMetadataAndFiltersDeleted() throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        guard let db else { return }
        defer { sqlite3_close(db) }

        try executeSQL(db, sql: """
        CREATE TABLE ZCLOUDRECORDING (
            Z_PK INTEGER PRIMARY KEY,
            ZPATH TEXT,
            ZUNIQUEID TEXT,
            ZCUSTOMLABEL TEXT,
            ZENCRYPTEDTITLE TEXT,
            ZDATE REAL,
            ZEVICTIONDATE REAL,
            ZDURATION REAL
        );
        """)

        let refDate: Double = 790_000_000.0
        try executeSQL(db, sql: """
        INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABEL, ZENCRYPTEDTITLE, ZDATE, ZEVICTIONDATE, ZDURATION)
        VALUES
            ('20261216 100000-UUID1.m4a', 'UUID1', 'Weekly Sync', 'Ignored Encrypted', \(refDate), NULL, 125.5),
            ('20261216 110000-UUID2.m4a', 'UUID2', '', 'Encrypted Title', \(refDate + 60), NULL, 42.0),
            ('20261216 120000-UUID3.m4a', 'UUID3', 'Deleted Note', NULL, \(refDate + 120), \(refDate + 200), 18.0);
        """)

        let reader = CloudRecordingsDBReader()

        let activeOnly = reader.readRecordings(from: dbURL, includeDeleted: false)
        #expect(activeOnly.count == 2)
        #expect(activeOnly[0].uniqueID == "UUID1")
        #expect(activeOnly[0].title == "Weekly Sync")
        #expect(activeOnly[0].isDeleted == false)
        #expect(activeOnly[0].durationSeconds == 125.5)
        #expect(activeOnly[0].recordedAt == Date(timeIntervalSinceReferenceDate: refDate))

        #expect(activeOnly[1].uniqueID == "UUID2")
        #expect(activeOnly[1].title == "Encrypted Title")
        #expect(activeOnly[1].isDeleted == false)

        let allRecords = reader.readRecordings(from: dbURL, includeDeleted: true)
        #expect(allRecords.count == 3)
        #expect(allRecords[2].uniqueID == "UUID3")
        #expect(allRecords[2].isDeleted == true)

        let byFilename = reader.readMetadataByFilename(from: dbURL, includeDeleted: true)
        #expect(byFilename["20261216 100000-UUID1.m4a"]?.title == "Weekly Sync")
        #expect(byFilename["20261216 120000-UUID3.m4a"]?.isDeleted == true)
    }

    @Test("Gracefully falls back when DB is missing or schema differs")
    func gracefulFallbackOnMissingOrDifferentSchema() throws {
        let reader = CloudRecordingsDBReader()

        let missingURL = makeTempDBURL()
        #expect(reader.readRecordings(from: missingURL).isEmpty)

        let differentSchemaURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: differentSchemaURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(differentSchemaURL.path, &db) == SQLITE_OK)
        guard let db else { return }

        try executeSQL(db, sql: """
        CREATE TABLE ZCLOUDRECORDING (
            Z_PK INTEGER PRIMARY KEY,
            ZPATH TEXT,
            ZDATE REAL
        );
        INSERT INTO ZCLOUDRECORDING (ZPATH, ZDATE) VALUES ('clip.m4a', 790000000.0);
        """)
        sqlite3_close(db)

        let records = reader.readRecordings(from: differentSchemaURL)
        #expect(records.count == 1)
        #expect(records[0].path == "clip.m4a")
        #expect(records[0].title == nil)
        #expect(records[0].isDeleted == false)
    }

    @Test("Falls through ISO-8601 ZCUSTOMLABEL to ZCUSTOMLABELFORSORTING or ZENCRYPTEDTITLE and indexes UUID prefix")
    func fallsThroughISOCustomLabelToSortingLabel() throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        guard let db else { return }
        defer { sqlite3_close(db) }

        try executeSQL(db, sql: """
        CREATE TABLE ZCLOUDRECORDING (
            Z_PK INTEGER PRIMARY KEY,
            ZPATH TEXT,
            ZUNIQUEID TEXT,
            ZCUSTOMLABEL TEXT,
            ZCUSTOMLABELFORSORTING TEXT,
            ZENCRYPTEDTITLE TEXT,
            ZDATE REAL,
            ZEVICTIONDATE REAL
        );
        INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABEL, ZCUSTOMLABELFORSORTING, ZENCRYPTEDTITLE, ZDATE, ZEVICTIONDATE)
        VALUES
            ('20261215 185940-6E4BA475.m4a', '6E4BA475-22B4-4BC3-838C-C246B3F6CEBE', '2026-12-15T10:59:40Z', '中博装饰沟通', NULL, 790000000.0, NULL),
            ('20261216 100000-ABCDEF12.m4a', 'ABCDEF12-1111-2222-3333-444455556666', '2026-12-16T02:00:00Z', '', '南鸿方案讨论', 790000100.0, NULL);
        """)

        let reader = CloudRecordingsDBReader()
        let byFilename = reader.readMetadataByFilename(from: dbURL, includeDeleted: true)

        #expect(byFilename["20261215 185940-6E4BA475.m4a"]?.title == "中博装饰沟通")
        #expect(byFilename["6E4BA475"]?.title == "中博装饰沟通")
        #expect(byFilename["20261216 100000-ABCDEF12.m4a"]?.title == "南鸿方案讨论")
        #expect(CloudRecordingsDBReader.isISO8601TimestampLike("2026-12-15T10:59:40Z") == true)
        #expect(CloudRecordingsDBReader.isISO8601TimestampLike("中博装饰沟通") == false)
    }

    @Test("Active record is not overwritten by deleted record sharing filename or UUID prefix")
    func activeRecordNotOverwrittenByDeletedRecord() throws {
        let dbURL = makeTempDBURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }

        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        guard let db else { return }
        defer { sqlite3_close(db) }

        try executeSQL(db, sql: """
        CREATE TABLE ZCLOUDRECORDING (
            Z_PK INTEGER PRIMARY KEY,
            ZPATH TEXT,
            ZUNIQUEID TEXT,
            ZCUSTOMLABEL TEXT,
            ZDATE REAL,
            ZEVICTIONDATE REAL
        );
        INSERT INTO ZCLOUDRECORDING (ZPATH, ZUNIQUEID, ZCUSTOMLABEL, ZDATE, ZEVICTIONDATE)
        VALUES
            ('shared-name.m4a', 'AAAA1111-0000-0000-0000-000000000001', 'Active Recording', 790000000.0, NULL),
            ('shared-name.m4a', 'AAAA1111-9999-9999-9999-999999999999', 'Deleted Duplicate', 790000010.0, 790000020.0);
        """)

        let reader = CloudRecordingsDBReader()
        let map = reader.readMetadataByFilename(from: dbURL, includeDeleted: true)

        #expect(map["shared-name.m4a"]?.isDeleted == false)
        #expect(map["shared-name.m4a"]?.title == "Active Recording")
        #expect(map["AAAA1111"]?.isDeleted == false)
        #expect(map["AAAA1111"]?.title == "Active Recording")
    }
}
