import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteStateStoreError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case recordNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(msg): return "SQLite open failed: \(msg)"
        case let .prepareFailed(msg): return "SQLite prepare failed: \(msg)"
        case let .stepFailed(msg): return "SQLite step failed: \(msg)"
        case let .recordNotFound(id): return "Recording not found: \(id)"
        }
    }
}

private final class SQLiteHandle: @unchecked Sendable {
    let db: OpaquePointer

    init(path: String) throws {
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &pointer, flags, nil) != SQLITE_OK {
            let msg = pointer.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let pointer { sqlite3_close(pointer) }
            throw SQLiteStateStoreError.openFailed(msg)
        }
        guard let db = pointer else {
            throw SQLiteStateStoreError.openFailed("Null database handle")
        }
        self.db = db
    }

    deinit {
        sqlite3_close(db)
    }
}

public actor SQLiteStateStore {
    private let handle: SQLiteHandle

    public init(databaseURL: URL = ClerkPaths.defaultDatabaseURL) throws {
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let handle = try SQLiteHandle(path: databaseURL.path)
        try Self.execute("PRAGMA journal_mode = WAL;", on: handle.db)
        try Self.execute("PRAGMA foreign_keys = ON;", on: handle.db)
        try Self.createSchema(on: handle.db)
        self.handle = handle
    }

    // MARK: - Baseline & Discovery

    public func hasInitializedBaseline() throws -> Bool {
        try getAppState(key: "baseline_initialized_at") != nil
    }

    public func markBaselineInitialized(at date: Date = Date()) throws {
        try setAppState(key: "baseline_initialized_at", value: String(Int(date.timeIntervalSince1970)))
    }

    @discardableResult
    public func recordBaselineIgnored(_ audios: [DiscoveredAudio]) throws -> Int {
        var inserted = 0
        let now = Int64(Date().timeIntervalSince1970)
        for audio in audios where !audio.isDeleted {
            let sql = """
            INSERT INTO recordings (
                id, source_id, source_path, content_hash, title, recorded_at,
                duration_seconds, status, attempt_count, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
            ON CONFLICT(source_path, content_hash) DO NOTHING;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: UUID().uuidString)
            bindText(stmt, index: 2, value: audio.sourceID)
            bindText(stmt, index: 3, value: audio.fileURL.path)
            bindText(stmt, index: 4, value: audio.contentHash)
            bindOptionalText(stmt, index: 5, value: audio.title)
            sqlite3_bind_int64(stmt, 6, Int64(audio.recordedAt.timeIntervalSince1970))
            bindOptionalDouble(stmt, index: 7, value: audio.durationSeconds)
            bindText(stmt, index: 8, value: RecordingStatus.ignoredExisting.rawValue)
            sqlite3_bind_int64(stmt, 9, now)
            sqlite3_bind_int64(stmt, 10, now)
            try stepDone(stmt)
            if sqlite3_changes(handle.db) > 0 {
                inserted += 1
            }
        }
        return inserted
    }

    public func registerDiscovered(
        _ audio: DiscoveredAudio,
        initialStatus: RecordingStatus = .discovered,
        reprocessOnHashChange: Bool = false
    ) throws -> (record: RecordingRecord, isNew: Bool) {
        if let existing = try findRecording(sourcePath: audio.fileURL.path, contentHash: audio.contentHash) {
            return (existing, false)
        }
        if !reprocessOnHashChange, let existingPath = try findLatestRecording(sourcePath: audio.fileURL.path) {
            return (existingPath, false)
        }

        let now = Date()
        let record = RecordingRecord(
            id: UUID().uuidString,
            sourceID: audio.sourceID,
            sourcePath: audio.fileURL.path,
            contentHash: audio.contentHash,
            title: audio.title,
            recordedAt: audio.recordedAt,
            durationSeconds: audio.durationSeconds,
            status: initialStatus,
            attemptCount: 0,
            createdAt: now,
            updatedAt: now
        )

        let sql = """
        INSERT INTO recordings (
            id, source_id, source_path, content_hash, title, recorded_at,
            duration_seconds, status, attempt_count, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: record.id)
        bindText(stmt, index: 2, value: record.sourceID)
        bindText(stmt, index: 3, value: record.sourcePath)
        bindText(stmt, index: 4, value: record.contentHash)
        bindOptionalText(stmt, index: 5, value: record.title)
        sqlite3_bind_int64(stmt, 6, Int64(record.recordedAt.timeIntervalSince1970))
        bindOptionalDouble(stmt, index: 7, value: record.durationSeconds)
        bindText(stmt, index: 8, value: record.status.rawValue)
        sqlite3_bind_int64(stmt, 9, Int64(record.createdAt.timeIntervalSince1970))
        sqlite3_bind_int64(stmt, 10, Int64(record.updatedAt.timeIntervalSince1970))
        try stepDone(stmt)
        return (record, true)
    }

    // MARK: - Recording Queries & Updates

    public func recording(id: String) throws -> RecordingRecord? {
        let sql = "SELECT * FROM recordings WHERE id = ? LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readRecordingRow(stmt)
    }

    public func findRecording(sourcePath: String, contentHash: String) throws -> RecordingRecord? {
        let sql = "SELECT * FROM recordings WHERE source_path = ? AND content_hash = ? LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourcePath)
        bindText(stmt, index: 2, value: contentHash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readRecordingRow(stmt)
    }

    public func findLatestRecording(sourcePath: String) throws -> RecordingRecord? {
        let sql = "SELECT * FROM recordings WHERE source_path = ? ORDER BY updated_at DESC LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sourcePath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readRecordingRow(stmt)
    }

    public func listRecordings(
        statuses: [RecordingStatus]? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) throws -> [RecordingRecord] {
        var sql = "SELECT * FROM recordings"
        if let statuses, !statuses.isEmpty {
            let placeholders = statuses.map { _ in "?" }.joined(separator: ", ")
            sql += " WHERE status IN (\(placeholders))"
        }
        sql += " ORDER BY recorded_at DESC LIMIT ? OFFSET ?;"

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        if let statuses, !statuses.isEmpty {
            for s in statuses {
                bindText(stmt, index: idx, value: s.rawValue)
                idx += 1
            }
        }
        sqlite3_bind_int(stmt, idx, Int32(limit))
        sqlite3_bind_int(stmt, idx + 1, Int32(offset))

        var results: [RecordingRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(readRecordingRow(stmt))
        }
        return results
    }

    public func countRecordings(status: RecordingStatus) throws -> Int {
        let sql = "SELECT COUNT(*) FROM recordings WHERE status = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: status.rawValue)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    public func updateStatus(
        recordingID: String,
        status: RecordingStatus,
        errorStage: String? = nil,
        errorMessage: String? = nil,
        incrementAttempt: Bool = false
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let attemptExpr = incrementAttempt ? "attempt_count + 1" : "attempt_count"
        let sql = """
        UPDATE recordings
        SET status = ?,
            error_stage = ?,
            error_message = ?,
            attempt_count = \(attemptExpr),
            updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: status.rawValue)
        bindOptionalText(stmt, index: 2, value: errorStage)
        bindOptionalText(stmt, index: 3, value: errorMessage)
        sqlite3_bind_int64(stmt, 4, now)
        bindText(stmt, index: 5, value: recordingID)
        try stepDone(stmt)
        if sqlite3_changes(handle.db) == 0 {
            throw SQLiteStateStoreError.recordNotFound(recordingID)
        }
    }

    public func updateMetadata(
        recordingID: String,
        title: String? = nil,
        summaryTitle: String? = nil,
        durationSeconds: Double? = nil,
        transcriptJSONPath: String? = nil,
        artifactJSONPath: String? = nil,
        localMarkdownPath: String? = nil
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let sql = """
        UPDATE recordings
        SET title = COALESCE(?, title),
            summary_title = COALESCE(?, summary_title),
            duration_seconds = COALESCE(?, duration_seconds),
            transcript_json_path = COALESCE(?, transcript_json_path),
            artifact_json_path = COALESCE(?, artifact_json_path),
            local_markdown_path = COALESCE(?, local_markdown_path),
            updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, index: 1, value: title)
        bindOptionalText(stmt, index: 2, value: summaryTitle)
        bindOptionalDouble(stmt, index: 3, value: durationSeconds)
        bindOptionalText(stmt, index: 4, value: transcriptJSONPath)
        bindOptionalText(stmt, index: 5, value: artifactJSONPath)
        bindOptionalText(stmt, index: 6, value: localMarkdownPath)
        sqlite3_bind_int64(stmt, 7, now)
        bindText(stmt, index: 8, value: recordingID)
        try stepDone(stmt)
        if sqlite3_changes(handle.db) == 0 {
            throw SQLiteStateStoreError.recordNotFound(recordingID)
        }
    }

    public func requeueRecording(id: String, forceFresh: Bool = false) throws -> RecordingRecord {
        if forceFresh {
            let now = Int64(Date().timeIntervalSince1970)
            let sql = """
            UPDATE recordings
            SET status = ?,
                error_stage = NULL,
                error_message = NULL,
                summary_title = NULL,
                transcript_json_path = NULL,
                artifact_json_path = NULL,
                updated_at = ?
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: RecordingStatus.queued.rawValue)
            sqlite3_bind_int64(stmt, 2, now)
            bindText(stmt, index: 3, value: id)
            try stepDone(stmt)
            if sqlite3_changes(handle.db) == 0 {
                throw SQLiteStateStoreError.recordNotFound(id)
            }

            let delSQL = "DELETE FROM deliveries WHERE recording_id = ?;"
            let delStmt = try prepare(delSQL)
            defer { sqlite3_finalize(delStmt) }
            bindText(delStmt, index: 1, value: id)
            try stepDone(delStmt)
        } else {
            try updateStatus(recordingID: id, status: .queued, errorStage: nil, errorMessage: nil)
        }
        guard let record = try recording(id: id) else {
            throw SQLiteStateStoreError.recordNotFound(id)
        }
        return record
    }

    public func resetRecordingToUnprocessed(id: String) throws -> RecordingRecord {
        try clearArtifactsAndSetStatus(id: id, status: .ignoredExisting)
    }

    public func hideRecording(id: String) throws -> RecordingRecord {
        try clearArtifactsAndSetStatus(id: id, status: .hidden)
    }

    @discardableResult
    public func restoreHiddenRecordings(matchingPaths: Set<String>? = nil) throws -> Int {
        let hiddenRecords = try listRecordings(statuses: [.hidden], limit: 2000, offset: 0)
        guard !hiddenRecords.isEmpty else { return 0 }

        let now = Int64(Date().timeIntervalSince1970)
        var restored = 0
        for record in hiddenRecords {
            if let matchingPaths, !matchingPaths.contains(record.sourcePath) {
                continue
            }
            let sql = "UPDATE recordings SET status = ?, updated_at = ? WHERE id = ?;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: RecordingStatus.ignoredExisting.rawValue)
            sqlite3_bind_int64(stmt, 2, now)
            bindText(stmt, index: 3, value: record.id)
            try stepDone(stmt)
            if sqlite3_changes(handle.db) > 0 {
                restored += 1
            }
        }
        return restored
    }

    private func clearArtifactsAndSetStatus(id: String, status: RecordingStatus) throws -> RecordingRecord {
        let now = Int64(Date().timeIntervalSince1970)
        let sql = """
        UPDATE recordings
        SET status = ?,
            error_stage = NULL,
            error_message = NULL,
            attempt_count = 0,
            summary_title = NULL,
            transcript_json_path = NULL,
            artifact_json_path = NULL,
            local_markdown_path = NULL,
            updated_at = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: status.rawValue)
        sqlite3_bind_int64(stmt, 2, now)
        bindText(stmt, index: 3, value: id)
        try stepDone(stmt)
        if sqlite3_changes(handle.db) == 0 {
            throw SQLiteStateStoreError.recordNotFound(id)
        }

        let delSQL = "DELETE FROM deliveries WHERE recording_id = ?;"
        let delStmt = try prepare(delSQL)
        defer { sqlite3_finalize(delStmt) }
        bindText(delStmt, index: 1, value: id)
        try stepDone(delStmt)

        guard let record = try recording(id: id) else {
            throw SQLiteStateStoreError.recordNotFound(id)
        }
        return record
    }

    @discardableResult
    public func updateTitleIfImproved(sourcePath: String, sourceID: String, newTitle: String) throws -> Bool {
        let trimmedNew = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty, !RecordingTitleHelper.isMachineGeneratedTitle(trimmedNew) else {
            return false
        }

        let existing: RecordingRecord?
        if let byPath = try findLatestRecording(sourcePath: sourcePath) {
            existing = byPath
        } else {
            let sql = "SELECT * FROM recordings WHERE source_id = ? ORDER BY updated_at DESC LIMIT 1;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceID)
            existing = sqlite3_step(stmt) == SQLITE_ROW ? readRecordingRow(stmt) : nil
        }

        guard let record = existing else { return false }
        let shouldUpdate: Bool
        if RecordingTitleHelper.isMachineGeneratedTitle(record.title) {
            shouldUpdate = true
        } else if record.status == .ignoredExisting, record.title != trimmedNew {
            shouldUpdate = true
        } else {
            shouldUpdate = false
        }

        guard shouldUpdate else { return false }
        let now = Int64(Date().timeIntervalSince1970)
        let sql = "UPDATE recordings SET title = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: trimmedNew)
        sqlite3_bind_int64(stmt, 2, now)
        bindText(stmt, index: 3, value: record.id)
        try stepDone(stmt)
        return sqlite3_changes(handle.db) > 0
    }

    public func recoverInFlightRecordings() throws -> [RecordingRecord] {
        let inFlight: [RecordingStatus] = [
            .discovered, .stabilizing, .decoding, .transcribing,
            .diarizing, .aligning, .summarizing, .archiving, .notifying
        ]
        let records = try listRecordings(statuses: inFlight, limit: 500)
        for record in records {
            try updateStatus(recordingID: record.id, status: .queued)
        }
        return try listRecordings(statuses: [.queued], limit: 500)
    }

    // MARK: - Deliveries

    @discardableResult
    public func upsertDelivery(
        recordingID: String,
        channelType: DeliveryChannelType,
        channelID: String,
        status: DeliveryStatus,
        externalID: String? = nil,
        externalURL: String? = nil,
        lastError: String? = nil,
        incrementAttempt: Bool = false
    ) throws -> DeliveryRecord {
        let now = Int64(Date().timeIntervalSince1970)
        let id = UUID().uuidString
        let attemptBump = incrementAttempt ? 1 : 0
        let sql = """
        INSERT INTO deliveries (
            id, recording_id, channel_type, channel_id, status,
            external_id, external_url, attempt_count, last_error, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(recording_id, channel_type, channel_id) DO UPDATE SET
            status = excluded.status,
            external_id = COALESCE(excluded.external_id, deliveries.external_id),
            external_url = COALESCE(excluded.external_url, deliveries.external_url),
            attempt_count = deliveries.attempt_count + ?,
            last_error = excluded.last_error,
            updated_at = excluded.updated_at;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        bindText(stmt, index: 2, value: recordingID)
        bindText(stmt, index: 3, value: channelType.rawValue)
        bindText(stmt, index: 4, value: channelID)
        bindText(stmt, index: 5, value: status.rawValue)
        bindOptionalText(stmt, index: 6, value: externalID)
        bindOptionalText(stmt, index: 7, value: externalURL)
        sqlite3_bind_int(stmt, 8, Int32(attemptBump))
        bindOptionalText(stmt, index: 9, value: lastError)
        sqlite3_bind_int64(stmt, 10, now)
        sqlite3_bind_int(stmt, 11, Int32(attemptBump))
        try stepDone(stmt)

        return try deliveries(forRecordingID: recordingID)
            .first { $0.channelType == channelType && $0.channelID == channelID }!
    }

    public func deliveries(forRecordingID recordingID: String) throws -> [DeliveryRecord] {
        let sql = "SELECT * FROM deliveries WHERE recording_id = ? ORDER BY updated_at ASC;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: recordingID)
        var results: [DeliveryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(readDeliveryRow(stmt))
        }
        return results
    }

    // MARK: - App State

    public func getAppState(key: String) throws -> String? {
        let sql = "SELECT value FROM app_state WHERE key = ? LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readOptionalText(stmt, index: 0)
    }

    public func setAppState(key: String, value: String) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let sql = """
        INSERT INTO app_state (key, value, updated_at) VALUES (?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        bindText(stmt, index: 2, value: value)
        sqlite3_bind_int64(stmt, 3, now)
        try stepDone(stmt)
    }

    // MARK: - Private SQLite Helpers

    private static func createSchema(on db: OpaquePointer) throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS recordings (
            id TEXT PRIMARY KEY,
            source_id TEXT NOT NULL,
            source_path TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            title TEXT,
            recorded_at INTEGER NOT NULL,
            duration_seconds REAL,
            status TEXT NOT NULL,
            error_stage TEXT,
            error_message TEXT,
            attempt_count INTEGER NOT NULL DEFAULT 0,
            transcript_json_path TEXT,
            artifact_json_path TEXT,
            local_markdown_path TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            summary_title TEXT,
            UNIQUE(source_path, content_hash)
        );
        """, on: db)
        try ensureColumnExists(table: "recordings", column: "summary_title", definition: "TEXT", on: db)
        try execute("CREATE INDEX IF NOT EXISTS idx_recordings_status ON recordings(status);", on: db)
        try execute("CREATE INDEX IF NOT EXISTS idx_recordings_recorded_at ON recordings(recorded_at DESC);", on: db)
        try execute("""
        CREATE TABLE IF NOT EXISTS deliveries (
            id TEXT PRIMARY KEY,
            recording_id TEXT NOT NULL REFERENCES recordings(id) ON DELETE CASCADE,
            channel_type TEXT NOT NULL,
            channel_id TEXT NOT NULL,
            status TEXT NOT NULL,
            external_id TEXT,
            external_url TEXT,
            attempt_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT,
            updated_at INTEGER NOT NULL,
            UNIQUE(recording_id, channel_type, channel_id)
        );
        """, on: db)
        try execute("""
        CREATE TABLE IF NOT EXISTS app_state (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL,
            updated_at INTEGER NOT NULL
        );
        """, on: db)
    }

    private static func ensureColumnExists(
        table: String,
        column: String,
        definition: String,
        on db: OpaquePointer
    ) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw SQLiteStateStoreError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }
        var exists = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let namePtr = sqlite3_column_text(stmt, 1),
               String(cString: namePtr) == column {
                exists = true
                break
            }
        }
        if !exists {
            try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);", on: db)
        }
    }

    private static func execute(_ sql: String, on db: OpaquePointer) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let msg = errorMessage.map { String(cString: $0) } ?? "Unknown SQLite error"
            sqlite3_free(errorMessage)
            throw SQLiteStateStoreError.stepFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle.db, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(handle.db))
            throw SQLiteStateStoreError.prepareFailed(msg)
        }
        guard let stmt else {
            throw SQLiteStateStoreError.prepareFailed("Null statement")
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE {
            let msg = String(cString: sqlite3_errmsg(handle.db))
            throw SQLiteStateStoreError.stepFailed(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        _ = value.withCString { cStr in
            sqlite3_bind_text(stmt, index, cStr, -1, SQLITE_TRANSIENT)
        }
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readText(_ stmt: OpaquePointer, index: Int32) -> String {
        readOptionalText(stmt, index: index) ?? ""
    }

    private func readOptionalText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cStr)
    }

    private func readOptionalDouble(_ stmt: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(stmt, index)
    }

    private func readRecordingRow(_ stmt: OpaquePointer) -> RecordingRecord {
        RecordingRecord(
            id: readText(stmt, index: 0),
            sourceID: readText(stmt, index: 1),
            sourcePath: readText(stmt, index: 2),
            contentHash: readText(stmt, index: 3),
            title: readOptionalText(stmt, index: 4),
            summaryTitle: sqlite3_column_count(stmt) > 16 ? readOptionalText(stmt, index: 16) : nil,
            recordedAt: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 5))),
            durationSeconds: readOptionalDouble(stmt, index: 6),
            status: RecordingStatus(rawValue: readText(stmt, index: 7)) ?? .failed,
            errorStage: readOptionalText(stmt, index: 8),
            errorMessage: readOptionalText(stmt, index: 9),
            attemptCount: Int(sqlite3_column_int(stmt, 10)),
            transcriptJSONPath: readOptionalText(stmt, index: 11),
            artifactJSONPath: readOptionalText(stmt, index: 12),
            localMarkdownPath: readOptionalText(stmt, index: 13),
            createdAt: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 14))),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 15)))
        )
    }

    private func readDeliveryRow(_ stmt: OpaquePointer) -> DeliveryRecord {
        DeliveryRecord(
            id: readText(stmt, index: 0),
            recordingID: readText(stmt, index: 1),
            channelType: DeliveryChannelType(rawValue: readText(stmt, index: 2)) ?? .archive,
            channelID: readText(stmt, index: 3),
            status: DeliveryStatus(rawValue: readText(stmt, index: 4)) ?? .failed,
            externalID: readOptionalText(stmt, index: 5),
            externalURL: readOptionalText(stmt, index: 6),
            attemptCount: Int(sqlite3_column_int(stmt, 7)),
            lastError: readOptionalText(stmt, index: 8),
            updatedAt: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(stmt, 9)))
        )
    }
}
