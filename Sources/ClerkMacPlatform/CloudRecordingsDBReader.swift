import Foundation
import SQLite3

/// Metadata extracted from Voice Memos' `CloudRecordings.db` (`ZCLOUDRECORDING`).
public struct CloudRecordingMetadata: Sendable, Equatable {
    public let path: String?
    public let uniqueID: String?
    public let title: String?
    public let recordedAt: Date?
    public let isDeleted: Bool
    public let durationSeconds: Double?

    public init(
        path: String? = nil,
        uniqueID: String? = nil,
        title: String? = nil,
        recordedAt: Date? = nil,
        isDeleted: Bool = false,
        durationSeconds: Double? = nil
    ) {
        self.path = path
        self.uniqueID = uniqueID
        self.title = title
        self.recordedAt = recordedAt
        self.isDeleted = isDeleted
        self.durationSeconds = durationSeconds
    }
}

/// Read-only SQLite reader for Apple Voice Memos `CloudRecordings.db`.
/// Gracefully falls back to empty metadata if the database is missing, unreadable,
/// or its CoreData schema changes across macOS updates.
public struct CloudRecordingsDBReader: Sendable {
    public init() {}

    /// Reads recording metadata from `ZCLOUDRECORDING` using `SQLITE_OPEN_READONLY`.
    public func readRecordings(from dbURL: URL, includeDeleted: Bool = true) -> [CloudRecordingMetadata] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return []
        }

        var db: OpaquePointer?
        let openResult = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openResult == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let availableColumns = fetchColumns(db: db, tableName: "ZCLOUDRECORDING")
        guard !availableColumns.isEmpty else {
            return []
        }

        let candidateColumns = [
            "ZPATH",
            "ZUNIQUEID",
            "ZCUSTOMLABEL",
            "ZCUSTOMLABELFORSORTING",
            "ZENCRYPTEDTITLE",
            "ZDATE",
            "ZEVICTIONDATE",
            "ZDURATION",
        ]
        let selectedColumns = candidateColumns.filter { availableColumns.contains($0) }
        guard !selectedColumns.isEmpty else {
            return []
        }

        var query = "SELECT \(selectedColumns.joined(separator: ", ")) FROM ZCLOUDRECORDING"
        if !includeDeleted, availableColumns.contains("ZEVICTIONDATE") {
            query += " WHERE ZEVICTIONDATE IS NULL"
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        let columnIndices = Dictionary(
            uniqueKeysWithValues: selectedColumns.enumerated().map { ($0.element, Int32($0.offset)) }
        )

        var results: [CloudRecordingMetadata] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let path = columnIndices["ZPATH"].flatMap { readString(statement: statement, index: $0) }
            let uniqueID = columnIndices["ZUNIQUEID"].flatMap { readString(statement: statement, index: $0) }
            let customLabel = columnIndices["ZCUSTOMLABEL"].flatMap { readString(statement: statement, index: $0) }
            let customLabelForSorting = columnIndices["ZCUSTOMLABELFORSORTING"].flatMap { readString(statement: statement, index: $0) }
            let encryptedTitle = columnIndices["ZENCRYPTEDTITLE"].flatMap { readTitleString(statement: statement, index: $0) }

            let title = Self.resolvePreferredTitle(
                customLabel: customLabel,
                customLabelForSorting: customLabelForSorting,
                encryptedTitle: encryptedTitle
            )

            let recordedAt: Date?
            if let dateIndex = columnIndices["ZDATE"], sqlite3_column_type(statement, dateIndex) != SQLITE_NULL {
                let referenceSeconds = sqlite3_column_double(statement, dateIndex)
                recordedAt = Date(timeIntervalSinceReferenceDate: referenceSeconds)
            } else {
                recordedAt = nil
            }

            let isDeleted: Bool
            if let evictionIndex = columnIndices["ZEVICTIONDATE"] {
                isDeleted = sqlite3_column_type(statement, evictionIndex) != SQLITE_NULL
            } else {
                isDeleted = false
            }

            let durationSeconds: Double?
            if let durationIndex = columnIndices["ZDURATION"], sqlite3_column_type(statement, durationIndex) != SQLITE_NULL {
                let value = sqlite3_column_double(statement, durationIndex)
                durationSeconds = value > 0 ? value : nil
            } else {
                durationSeconds = nil
            }

            results.append(
                CloudRecordingMetadata(
                    path: path,
                    uniqueID: uniqueID,
                    title: title,
                    recordedAt: recordedAt,
                    isDeleted: isDeleted,
                    durationSeconds: durationSeconds
                )
            )
        }

        return results
    }

    /// Returns metadata keyed by filename (`lastPathComponent` of `ZPATH`), stem, `ZUNIQUEID`, and UUID prefix.
    public func readMetadataByFilename(from dbURL: URL, includeDeleted: Bool = true) -> [String: CloudRecordingMetadata] {
        let records = readRecordings(from: dbURL, includeDeleted: includeDeleted)
        return Self.buildMetadataMap(from: records)
    }

    static func buildMetadataMap(from records: [CloudRecordingMetadata]) -> [String: CloudRecordingMetadata] {
        var map: [String: CloudRecordingMetadata] = [:]
        for record in records {
            if let path = record.path, !path.isEmpty {
                let fileURL = URL(fileURLWithPath: path)
                let filename = fileURL.lastPathComponent
                let stem = fileURL.deletingPathExtension().lastPathComponent
                insertIfPreferred(record, forKey: filename, into: &map)
                insertIfPreferred(record, forKey: path, into: &map)
                if !stem.isEmpty {
                    insertIfPreferred(record, forKey: stem, into: &map)
                }
            }
            if let uniqueID = record.uniqueID, !uniqueID.isEmpty {
                insertIfPreferred(record, forKey: uniqueID, into: &map)
                if let shortPrefix = uniqueID.split(separator: "-").first.map({ String($0).uppercased() }),
                   !shortPrefix.isEmpty {
                    insertIfPreferred(record, forKey: shortPrefix, into: &map)
                }
            }
        }
        return map
    }

    private static func insertIfPreferred(
        _ record: CloudRecordingMetadata,
        forKey key: String,
        into map: inout [String: CloudRecordingMetadata]
    ) {
        if let existing = map[key] {
            if existing.isDeleted && !record.isDeleted {
                map[key] = record
            }
        } else {
            map[key] = record
        }
    }

    private func fetchColumns(db: OpaquePointer, tableName: String) -> Set<String> {
        var statement: OpaquePointer?
        let pragma = "PRAGMA table_info(\(tableName))"
        guard sqlite3_prepare_v2(db, pragma, -1, &statement, nil) == SQLITE_OK, let statement else {
            return []
        }
        defer { sqlite3_finalize(statement) }

        var columns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = readString(statement: statement, index: 1) {
                columns.insert(name.uppercased())
            }
        }
        return columns
    }

    private func readString(statement: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let cString = sqlite3_column_text(statement, index)
        else {
            return nil
        }
        return String(cString: cString)
    }

    public static func isISO8601TimestampLike(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let isoPattern = #"^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?$"#
        if trimmed.range(of: isoPattern, options: .regularExpression) != nil {
            return true
        }
        let stemPattern = #"^\d{8}[ _]\d{6}(?:-[A-Fa-f0-9]{4,})?$"#
        return trimmed.range(of: stemPattern, options: .regularExpression) != nil
    }

    static func resolvePreferredTitle(
        customLabel: String?,
        customLabelForSorting: String?,
        encryptedTitle: String?
    ) -> String? {
        let cleanedCustom = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedSorting = customLabelForSorting?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedEncrypted = encryptedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidates = [cleanedCustom, cleanedSorting, cleanedEncrypted]
        for candidate in candidates {
            if let candidate, !candidate.isEmpty, !isISO8601TimestampLike(candidate) {
                return candidate
            }
        }
        for candidate in [cleanedSorting, cleanedCustom, cleanedEncrypted] {
            if let candidate, !candidate.isEmpty {
                return candidate
            }
        }
        return nil
    }

    private func readTitleString(statement: OpaquePointer, index: Int32) -> String? {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_TEXT:
            return readString(statement: statement, index: index)
        case SQLITE_BLOB:
            guard let bytes = sqlite3_column_blob(statement, index) else {
                return nil
            }
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0 else { return nil }
            let data = Data(bytes: bytes, count: count)
            guard let decoded = String(data: data, encoding: .utf8) else {
                return nil
            }
            let hasControlChars = decoded.unicodeScalars.contains { scalar in
                CharacterSet.controlCharacters.contains(scalar) && scalar != "\n" && scalar != "\r" && scalar != "\t"
            }
            return hasControlChars ? nil : decoded
        default:
            return nil
        }
    }
}
