import ClerkCore
import CryptoKit
import Darwin
import Foundation

public struct CloudPendingRecording: Sendable, Equatable, Identifiable {
    public let id: String
    public let uniqueID: String?
    public let title: String
    public let recordedAt: Date?
    public let durationSeconds: Double?
    public let expectedPath: String?
    public let reason: String

    public init(
        id: String,
        uniqueID: String?,
        title: String,
        recordedAt: Date?,
        durationSeconds: Double?,
        expectedPath: String?,
        reason: String
    ) {
        self.id = id
        self.uniqueID = uniqueID
        self.title = title
        self.recordedAt = recordedAt
        self.durationSeconds = durationSeconds
        self.expectedPath = expectedPath
        self.reason = reason
    }
}

public struct SkippedScanEntry: Sendable, Equatable {
    public let filename: String
    public let pathExtension: String
    public let fileSize: UInt64
    public let isDirectory: Bool
    public let reason: String

    public init(
        filename: String,
        pathExtension: String,
        fileSize: UInt64,
        isDirectory: Bool,
        reason: String
    ) {
        self.filename = filename
        self.pathExtension = pathExtension
        self.fileSize = fileSize
        self.isDirectory = isDirectory
        self.reason = reason
    }
}

public struct DirectoryEntrySummary: Sendable, Equatable {
    public let name: String
    public let pathExtension: String
    public let fileSize: UInt64
    public let isDirectory: Bool
    public let modifiedAt: Date?

    public init(
        name: String,
        pathExtension: String,
        fileSize: UInt64,
        isDirectory: Bool,
        modifiedAt: Date?
    ) {
        self.name = name
        self.pathExtension = pathExtension
        self.fileSize = fileSize
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
    }
}

public struct VoiceMemosScanReport: Sendable, Equatable {
    public let scannedAt: Date
    public let recordingsDirectoryPath: String
    public let directoryExists: Bool
    public let totalDirectoryEntries: Int
    public let totalDatabaseRecords: Int
    public let activeDatabaseRecords: Int
    public let discovered: [DiscoveredAudio]
    public let cloudPending: [CloudPendingRecording]
    public let skippedEntries: [SkippedScanEntry]
    public let directoryEntries: [DirectoryEntrySummary]

    public var activeDiscoveredCount: Int {
        discovered.filter { !$0.isDeleted }.count
    }

    public init(
        scannedAt: Date = Date(),
        recordingsDirectoryPath: String,
        directoryExists: Bool = true,
        totalDirectoryEntries: Int,
        totalDatabaseRecords: Int,
        activeDatabaseRecords: Int,
        discovered: [DiscoveredAudio],
        cloudPending: [CloudPendingRecording],
        skippedEntries: [SkippedScanEntry],
        directoryEntries: [DirectoryEntrySummary]
    ) {
        self.scannedAt = scannedAt
        self.recordingsDirectoryPath = recordingsDirectoryPath
        self.directoryExists = directoryExists
        self.totalDirectoryEntries = totalDirectoryEntries
        self.totalDatabaseRecords = totalDatabaseRecords
        self.activeDatabaseRecords = activeDatabaseRecords
        self.discovered = discovered
        self.cloudPending = cloudPending
        self.skippedEntries = skippedEntries
        self.directoryEntries = directoryEntries
    }

    public func formattedDiagnosticLog() -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = [
            "=== Voice Memos Scan Report ===",
            "Scanned At: \(formatter.string(from: scannedAt))",
            "Directory: \(recordingsDirectoryPath)",
            "Directory Exists: \(directoryExists)",
            "Directory Entries: \(totalDirectoryEntries)",
            "CloudRecordings.db Total: \(totalDatabaseRecords), Active (non-deleted): \(activeDatabaseRecords)",
            "Discovered Audio Files: \(discovered.count) (active: \(activeDiscoveredCount))",
            "iCloud Pending (DB active without local audio): \(cloudPending.count)",
            "Skipped Directory Entries: \(skippedEntries.count)",
            "",
        ]

        if !cloudPending.isEmpty {
            lines.append("--- iCloud Pending Recordings ---")
            for item in cloudPending {
                let dateText = item.recordedAt.map { formatter.string(from: $0) } ?? "<unknown>"
                let durText = item.durationSeconds.map { String(format: "%.1fs", $0) } ?? "-"
                lines.append("• \(item.title) | date=\(dateText) | dur=\(durText) | uid=\(item.uniqueID ?? "-") | zpath=\(item.expectedPath ?? "<null>") | reason=\(item.reason)")
            }
            lines.append("")
        }

        if !skippedEntries.isEmpty {
            lines.append("--- Skipped Entries ---")
            for entry in skippedEntries {
                lines.append("• \(entry.filename) | ext=\(entry.pathExtension) | dir=\(entry.isDirectory) | size=\(entry.fileSize) | reason=\(entry.reason)")
            }
            lines.append("")
        }

        if !discovered.isEmpty {
            lines.append("--- Discovered Audio (latest 20) ---")
            for item in discovered.suffix(20).reversed() {
                let title = item.title ?? item.fileURL.lastPathComponent
                lines.append("• \(title) | file=\(item.fileURL.lastPathComponent) | uid=\(item.sourceID) | deleted=\(item.isDeleted) | date=\(formatter.string(from: item.recordedAt))")
            }
            lines.append("")
        }

        if !directoryEntries.isEmpty {
            lines.append("--- Directory Entries (latest 30) ---")
            for entry in directoryEntries.prefix(30) {
                let mod = entry.modifiedAt.map { formatter.string(from: $0) } ?? "-"
                lines.append("• \(entry.name) | ext=\(entry.pathExtension) | dir=\(entry.isDirectory) | size=\(entry.fileSize) | mtime=\(mod)")
            }
        }

        return lines.joined(separator: "\n")
    }

    public func formattedRedactedDiagnosticLog(homeDirectoryPath: String = NSHomeDirectory()) -> String {
        let formatter = ISO8601DateFormatter()
        let normalizedHome = homeDirectoryPath.hasSuffix("/") && homeDirectoryPath.count > 1
            ? String(homeDirectoryPath.dropLast())
            : homeDirectoryPath
        let redactedDir = normalizedHome.isEmpty
            ? recordingsDirectoryPath
            : recordingsDirectoryPath.replacingOccurrences(of: normalizedHome, with: "~")

        func redactFilename(_ name: String) -> String {
            let ext = URL(fileURLWithPath: name).pathExtension
            return ext.isEmpty ? "<redacted>" : "<redacted.\(ext)>"
        }

        func redactTitle(_ title: String) -> String {
            "<redacted len=\(title.count)>"
        }

        var lines: [String] = [
            "=== Voice Memos Scan Report (Redacted) ===",
            "Scanned At: \(formatter.string(from: scannedAt))",
            "Directory: \(redactedDir)",
            "Directory Exists: \(directoryExists)",
            "Directory Entries: \(totalDirectoryEntries)",
            "CloudRecordings.db Total: \(totalDatabaseRecords), Active (non-deleted): \(activeDatabaseRecords)",
            "Discovered Audio Files: \(discovered.count) (active: \(activeDiscoveredCount))",
            "iCloud Pending (DB active without local audio): \(cloudPending.count)",
            "Skipped Directory Entries: \(skippedEntries.count)",
            "",
        ]

        if !cloudPending.isEmpty {
            lines.append("--- iCloud Pending Recordings ---")
            for item in cloudPending {
                let dateText = item.recordedAt.map { formatter.string(from: $0) } ?? "<unknown>"
                let durText = item.durationSeconds.map { String(format: "%.1fs", $0) } ?? "-"
                lines.append("• \(redactTitle(item.title)) | date=\(dateText) | dur=\(durText) | reason=\(item.reason)")
            }
            lines.append("")
        }

        if !skippedEntries.isEmpty {
            lines.append("--- Skipped Entries ---")
            for entry in skippedEntries {
                lines.append("• \(redactFilename(entry.filename)) | ext=\(entry.pathExtension) | dir=\(entry.isDirectory) | size=\(entry.fileSize) | reason=\(entry.reason)")
            }
            lines.append("")
        }

        if !discovered.isEmpty {
            lines.append("--- Discovered Audio (latest 20) ---")
            for item in discovered.suffix(20).reversed() {
                let titleText = item.title.map { redactTitle($0) } ?? "<untitled>"
                lines.append("• \(titleText) | file=\(redactFilename(item.fileURL.lastPathComponent)) | deleted=\(item.isDeleted) | date=\(formatter.string(from: item.recordedAt))")
            }
            lines.append("")
        }

        if !directoryEntries.isEmpty {
            lines.append("--- Directory Entries (latest 30) ---")
            for entry in directoryEntries.prefix(30) {
                let mod = entry.modifiedAt.map { formatter.string(from: $0) } ?? "-"
                lines.append("• \(redactFilename(entry.name)) | ext=\(entry.pathExtension) | dir=\(entry.isDirectory) | size=\(entry.fileSize) | mtime=\(mod)")
            }
        }

        return lines.joined(separator: "\n")
    }
}

/// Discovers and watches Apple Voice Memos recordings in the shared Group Container,
/// enriching file discovery with read-only `CloudRecordings.db` metadata and SHA-256 content hashes.
public actor VoiceMemosSource: AudioSource {
    public nonisolated let id: String

    public static let supportedAudioExtensions: Set<String> = [
        "m4a", "qta", "caf", "wav", "mp4", "mov", "aac"
    ]

    private static let databaseExtensions: Set<String> = [
        "db", "db-wal", "db-shm", "sqlite", "sqlite-wal", "sqlite-shm"
    ]

    public static var defaultRecordingsDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent("group.com.apple.VoiceMemos.shared", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    private let recordingsDirectory: URL
    private let databaseURL: URL
    private let dbReader: CloudRecordingsDBReader
    private let periodicRescanInterval: TimeInterval

    private var onEvent: (@Sendable (AudioSourceEvent) -> Void)?
    private var onScanReport: (@Sendable (VoiceMemosScanReport) -> Void)?
    private var knownByPath: [String: DiscoveredAudio] = [:]
    private var hashCache: [String: (size: UInt64, mtime: TimeInterval, hash: String)] = [:]
    private var directorySource: DispatchSourceFileSystemObject?
    private var periodicTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var isWatching = false

    public init(
        id: String = "voice_memos",
        recordingsDirectory: URL = VoiceMemosSource.defaultRecordingsDirectory,
        databaseURL: URL? = nil,
        dbReader: CloudRecordingsDBReader = CloudRecordingsDBReader(),
        periodicRescanInterval: TimeInterval = 10.0
    ) {
        self.id = id
        self.recordingsDirectory = recordingsDirectory
        self.databaseURL = databaseURL ?? recordingsDirectory.appendingPathComponent("CloudRecordings.db")
        self.dbReader = dbReader
        self.periodicRescanInterval = periodicRescanInterval
    }

    public func setScanReportHandler(_ handler: (@Sendable (VoiceMemosScanReport) -> Void)?) {
        self.onScanReport = handler
    }

    @discardableResult
    public func startWatchingWithInitialReport(
        onEvent: @escaping @Sendable (AudioSourceEvent) -> Void
    ) async throws -> VoiceMemosScanReport? {
        await stopWatching()
        self.onEvent = onEvent
        self.isWatching = true

        var initialReport: VoiceMemosScanReport?
        if FileManager.default.fileExists(atPath: recordingsDirectory.path) {
            let report = try await scanSnapshotWithReport()
            initialReport = report
            self.knownByPath = Dictionary(uniqueKeysWithValues: report.discovered.map { ($0.fileURL.path, $0) })
            onScanReport?(report)
            startDirectoryMonitor()
        } else {
            self.knownByPath = [:]
        }

        let interval = max(1.0, periodicRescanInterval)
        periodicTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                try? await self?.rescan()
            }
        }
        return initialReport
    }

    public func startWatching(onEvent: @escaping @Sendable (AudioSourceEvent) -> Void) async throws {
        _ = try await startWatchingWithInitialReport(onEvent: onEvent)
    }

    public func stopWatching() async {
        isWatching = false
        debounceTask?.cancel()
        debounceTask = nil
        periodicTask?.cancel()
        periodicTask = nil
        directorySource?.cancel()
        directorySource = nil
        onEvent = nil
    }

    public func scanSnapshot() async throws -> [DiscoveredAudio] {
        try await scanSnapshotWithReport().discovered
    }

    public func scanSnapshotWithReport() async throws -> VoiceMemosScanReport {
        let fm = FileManager.default
        let dbRecords = dbReader.readRecordings(from: databaseURL, includeDeleted: true)
        let activeDBRecords = dbRecords.filter { !$0.isDeleted }
        let metadataMap = CloudRecordingsDBReader.buildMetadataMap(from: dbRecords)

        guard fm.fileExists(atPath: recordingsDirectory.path) else {
            let pending = buildCloudPending(
                activeRecords: activeDBRecords,
                discovered: [],
                skippedEntries: []
            )
            return VoiceMemosScanReport(
                recordingsDirectoryPath: recordingsDirectory.path,
                directoryExists: false,
                totalDirectoryEntries: 0,
                totalDatabaseRecords: dbRecords.count,
                activeDatabaseRecords: activeDBRecords.count,
                discovered: [],
                cloudPending: pending,
                skippedEntries: [],
                directoryEntries: []
            )
        }

        let resourceKeys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        let contents = try fm.contentsOfDirectory(
            at: recordingsDirectory,
            includingPropertiesForKeys: resourceKeys,
            options: []
        )

        var discovered: [DiscoveredAudio] = []
        var discoveredPaths: Set<String> = []
        var skippedEntries: [SkippedScanEntry] = []
        var directoryEntries: [DirectoryEntrySummary] = []

        for fileURL in contents {
            let filename = fileURL.lastPathComponent
            let ext = fileURL.pathExtension.lowercased()
            let resourceValues = try? fileURL.resourceValues(forKeys: Set(resourceKeys))
            let isDirectory = resourceValues?.isDirectory ?? false
            let fileSize = UInt64(max(0, resourceValues?.fileSize ?? 0))

            if !filename.hasPrefix("CloudRecordings.db") && filename != ".DS_Store" {
                directoryEntries.append(DirectoryEntrySummary(
                    name: filename,
                    pathExtension: ext,
                    fileSize: fileSize,
                    isDirectory: isDirectory,
                    modifiedAt: resourceValues?.contentModificationDate
                ))
            }

            if filename.hasPrefix("."), filename.lowercased().hasSuffix(".icloud") {
                let innerName = String(filename.dropFirst().dropLast(".icloud".count))
                let innerExt = URL(fileURLWithPath: innerName).pathExtension.lowercased()
                if Self.supportedAudioExtensions.contains(innerExt) {
                    try? fm.startDownloadingUbiquitousItem(at: fileURL)
                    skippedEntries.append(SkippedScanEntry(
                        filename: filename,
                        pathExtension: ext,
                        fileSize: fileSize,
                        isDirectory: isDirectory,
                        reason: "icloud_stub_downloading"
                    ))
                }
                continue
            }

            if filename.hasPrefix(".") {
                continue
            }

            if filename.hasPrefix("CloudRecordings.db") || Self.databaseExtensions.contains(ext) {
                continue
            }

            if isDirectory {
                let stem = fileURL.deletingPathExtension().lastPathComponent
                let shortSuffix = stem.split(separator: "-").last.map { String($0).uppercased() }
                let hasMatchedMetadata = metadataMap[filename] != nil
                    || metadataMap[stem] != nil
                    || shortSuffix.flatMap { metadataMap[$0] } != nil

                if ext == "composition" || hasMatchedMetadata {
                    if let innerAudioURL = findBestAudioFile(inside: fileURL, fileManager: fm) {
                        let matchedMetadata = lookupMetadata(for: fileURL, in: metadataMap)
                            ?? lookupMetadata(for: innerAudioURL, in: metadataMap)
                        switch ingestAudioFile(
                            innerAudioURL,
                            metadataOverride: matchedMetadata,
                            metadataMap: metadataMap,
                            fallbackStem: stem,
                            fileManager: fm
                        ) {
                        case let .success(item):
                            discoveredPaths.insert(canonicalPath(fileURL))
                            if discoveredPaths.insert(canonicalPath(item.fileURL)).inserted {
                                discovered.append(item)
                            }
                        case let .skipped(reason, size):
                            skippedEntries.append(SkippedScanEntry(
                                filename: filename,
                                pathExtension: ext,
                                fileSize: size,
                                isDirectory: true,
                                reason: reason
                            ))
                        }
                    } else {
                        skippedEntries.append(SkippedScanEntry(
                            filename: filename,
                            pathExtension: ext,
                            fileSize: fileSize,
                            isDirectory: true,
                            reason: "composition_no_audio"
                        ))
                    }
                } else {
                    skippedEntries.append(SkippedScanEntry(
                        filename: filename,
                        pathExtension: ext,
                        fileSize: fileSize,
                        isDirectory: true,
                        reason: "directory"
                    ))
                }
                continue
            }

            guard Self.supportedAudioExtensions.contains(ext) else {
                skippedEntries.append(SkippedScanEntry(
                    filename: filename,
                    pathExtension: ext,
                    fileSize: fileSize,
                    isDirectory: false,
                    reason: "unsupported_extension"
                ))
                continue
            }

            switch ingestAudioFile(
                fileURL,
                metadataOverride: nil,
                metadataMap: metadataMap,
                fallbackStem: nil,
                fileManager: fm
            ) {
            case let .success(item):
                if discoveredPaths.insert(canonicalPath(item.fileURL)).inserted {
                    discovered.append(item)
                }
            case let .skipped(reason, size):
                skippedEntries.append(SkippedScanEntry(
                    filename: filename,
                    pathExtension: ext,
                    fileSize: size,
                    isDirectory: false,
                    reason: reason
                ))
            }
        }

        // Fallback scan via CloudRecordings.db ZPATH for nested/relative paths not in top-level directory.
        for record in activeDBRecords {
            guard let rawPath = record.path?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else {
                continue
            }
            let resolvedURL = rawPath.hasPrefix("/")
                ? URL(fileURLWithPath: rawPath)
                : recordingsDirectory.appendingPathComponent(rawPath)

            guard !discoveredPaths.contains(canonicalPath(resolvedURL)),
                  fm.fileExists(atPath: resolvedURL.path) else {
                continue
            }

            var isDir: ObjCBool = false
            fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir)
            if isDir.boolValue {
                if let innerAudioURL = findBestAudioFile(inside: resolvedURL, fileManager: fm),
                   !discoveredPaths.contains(canonicalPath(innerAudioURL)),
                   case let .success(item) = ingestAudioFile(
                       innerAudioURL,
                       metadataOverride: record,
                       metadataMap: metadataMap,
                       fallbackStem: resolvedURL.deletingPathExtension().lastPathComponent,
                       fileManager: fm
                   ) {
                    discoveredPaths.insert(canonicalPath(resolvedURL))
                    if discoveredPaths.insert(canonicalPath(item.fileURL)).inserted {
                        discovered.append(item)
                    }
                }
            } else if Self.supportedAudioExtensions.contains(resolvedURL.pathExtension.lowercased()),
                      case let .success(item) = ingestAudioFile(
                          resolvedURL,
                          metadataOverride: record,
                          metadataMap: metadataMap,
                          fallbackStem: nil,
                          fileManager: fm
                      ) {
                if discoveredPaths.insert(canonicalPath(item.fileURL)).inserted {
                    discovered.append(item)
                }
            }
        }

        let sortedDiscovered = discovered.sorted { $0.recordedAt < $1.recordedAt }
        let cloudPending = buildCloudPending(
            activeRecords: activeDBRecords,
            discovered: sortedDiscovered,
            skippedEntries: skippedEntries
        )

        let sortedDirEntries = directoryEntries.sorted {
            ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast)
        }

        return VoiceMemosScanReport(
            recordingsDirectoryPath: recordingsDirectory.path,
            directoryExists: true,
            totalDirectoryEntries: contents.count,
            totalDatabaseRecords: dbRecords.count,
            activeDatabaseRecords: activeDBRecords.count,
            discovered: sortedDiscovered,
            cloudPending: cloudPending,
            skippedEntries: skippedEntries,
            directoryEntries: sortedDirEntries
        )
    }

    private func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    private enum IngestResult {
        case success(DiscoveredAudio)
        case skipped(reason: String, fileSize: UInt64)
    }

    private func ingestAudioFile(
        _ fileURL: URL,
        metadataOverride: CloudRecordingMetadata?,
        metadataMap: [String: CloudRecordingMetadata],
        fallbackStem: String?,
        fileManager: FileManager
    ) -> IngestResult {
        let resourceValues = try? fileURL.resourceValues(forKeys: [
            .isRegularFileKey,
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ])

        let fileSize = UInt64(max(0, resourceValues?.fileSize ?? 0))
        if resourceValues?.isRegularFile == false {
            return .skipped(reason: "not_regular_file", fileSize: fileSize)
        }

        if resourceValues?.isUbiquitousItem == true,
           resourceValues?.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fileManager.startDownloadingUbiquitousItem(at: fileURL)
            return .skipped(reason: "ubiquitous_not_downloaded", fileSize: fileSize)
        }

        if fileSize == 0 {
            return .skipped(reason: "zero_bytes", fileSize: 0)
        }

        let mtime = resourceValues?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let hash: String
        if let cached = hashCache[fileURL.path],
           cached.size == fileSize,
           abs(cached.mtime - mtime) < 0.001 {
            hash = cached.hash
        } else {
            do {
                let computed = try Self.sha256Hex(for: fileURL)
                hashCache[fileURL.path] = (fileSize, mtime, computed)
                hash = computed
            } catch {
                try? fileManager.startDownloadingUbiquitousItem(at: fileURL)
                return .skipped(reason: "read_error: \(error.localizedDescription)", fileSize: fileSize)
            }
        }

        let stem = fallbackStem ?? fileURL.deletingPathExtension().lastPathComponent
        let metadata = metadataOverride ?? lookupMetadata(for: fileURL, in: metadataMap)

        let recordedAt = metadata?.recordedAt
            ?? resourceValues?.creationDate
            ?? resourceValues?.contentModificationDate
            ?? Date()

        let item = DiscoveredAudio(
            sourceID: metadata?.uniqueID ?? stem,
            fileURL: fileURL,
            title: metadata?.title ?? stem,
            recordedAt: recordedAt,
            contentHash: hash,
            isDeleted: metadata?.isDeleted ?? false,
            durationSeconds: metadata?.durationSeconds
        )
        return .success(item)
    }

    private func lookupMetadata(
        for url: URL,
        in metadataMap: [String: CloudRecordingMetadata]
    ) -> CloudRecordingMetadata? {
        let filename = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        let shortSuffix = stem.split(separator: "-").last.map { String($0).uppercased() }
        return metadataMap[filename]
            ?? metadataMap[stem]
            ?? shortSuffix.flatMap { metadataMap[$0] }
    }

    private func findBestAudioFile(inside directoryURL: URL, fileManager: FileManager) -> URL? {
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var bestURL: URL?
        var bestScore: (priority: Int, size: UInt64) = (-1, 0)

        for case let candidateURL as URL in enumerator {
            let depth = candidateURL.pathComponents.count - directoryURL.pathComponents.count
            if depth > 2 {
                enumerator.skipDescendants()
                continue
            }
            let ext = candidateURL.pathExtension.lowercased()
            guard Self.supportedAudioExtensions.contains(ext) else { continue }
            let values = try? candidateURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile != false else { continue }
            let size = UInt64(max(0, values?.fileSize ?? 0))
            guard size > 0 else { continue }

            let priority = (ext == "m4a" || ext == "qta") ? 2 : 1
            if size > bestScore.size || (size == bestScore.size && priority > bestScore.priority) {
                bestURL = candidateURL
                bestScore = (priority, size)
            }
        }
        return bestURL
    }

    private func buildCloudPending(
        activeRecords: [CloudRecordingMetadata],
        discovered: [DiscoveredAudio],
        skippedEntries: [SkippedScanEntry]
    ) -> [CloudPendingRecording] {
        let discoveredSourceIDs = Set(discovered.map { $0.sourceID.uppercased() })
        let discoveredFilenames = Set(discovered.map { $0.fileURL.lastPathComponent })
        let discoveredStems = Set(discovered.map { $0.fileURL.deletingPathExtension().lastPathComponent })
        let skippedByName = Dictionary(
            skippedEntries.map { ($0.filename, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var pending: [CloudPendingRecording] = []
        for record in activeRecords {
            let uidUpper = record.uniqueID?.uppercased()
            let pathFilename = record.path.map { URL(fileURLWithPath: $0).lastPathComponent }
            let pathStem = record.path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }

            let isMatched = (uidUpper.map { discoveredSourceIDs.contains($0) } ?? false)
                || (pathFilename.map { discoveredFilenames.contains($0) } ?? false)
                || (pathStem.map { discoveredStems.contains($0) } ?? false)

            if isMatched { continue }

            let title = record.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = (title?.isEmpty == false ? title! : nil)
                ?? pathStem
                ?? record.uniqueID
                ?? "未命名录音"

            let reason: String
            if let pathFilename, !pathFilename.isEmpty {
                if let skipped = skippedByName[pathFilename] ?? skippedByName[".\(pathFilename).icloud"] {
                    reason = "本地音频文件正在下载或暂不可读（\(skipped.reason)）"
                } else {
                    reason = "本地缺少音频文件（\(pathFilename)），iCloud 尚未下载到本机"
                }
            } else {
                reason = "仅同步了元数据（ZPATH 为空），音频文件尚未下载到本机"
            }

            let pendingID = record.uniqueID ?? record.path ?? "\(displayTitle)-\(record.recordedAt?.timeIntervalSince1970 ?? 0)"
            pending.append(CloudPendingRecording(
                id: pendingID,
                uniqueID: record.uniqueID,
                title: displayTitle,
                recordedAt: record.recordedAt,
                durationSeconds: record.durationSeconds,
                expectedPath: record.path,
                reason: reason
            ))
        }

        return pending.sorted {
            ($0.recordedAt ?? .distantPast) > ($1.recordedAt ?? .distantPast)
        }
    }

    /// Performs an incremental rescan, optionally emitting `.discovered`, `.modified`, or `.removed` events.
    @discardableResult
    public func rescanWithReport(emitEvents: Bool) async throws -> VoiceMemosScanReport {
        if isWatching && directorySource == nil && FileManager.default.fileExists(atPath: recordingsDirectory.path) {
            startDirectoryMonitor()
        }

        let report = try await scanSnapshotWithReport()
        let currentByPath = Dictionary(uniqueKeysWithValues: report.discovered.map { ($0.fileURL.path, $0) })

        if emitEvents && isWatching {
            for (path, item) in currentByPath {
                if let existing = knownByPath[path] {
                    if existing.contentHash != item.contentHash
                        || existing.isDeleted != item.isDeleted
                        || existing.title != item.title {
                        onEvent?(.modified(item))
                    }
                } else {
                    onEvent?(.discovered(item))
                }
            }

            for (path, existing) in knownByPath where currentByPath[path] == nil {
                onEvent?(.removed(sourceID: existing.sourceID))
            }
        }

        knownByPath = currentByPath
        onScanReport?(report)
        return report
    }

    /// Performs an incremental rescan and emits `.discovered`, `.modified`, or `.removed` events.
    public func rescan() async throws {
        guard isWatching else { return }
        _ = try await rescanWithReport(emitEvents: true)
    }

    private func startDirectoryMonitor() {
        let fd = open(recordingsDirectory.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let queue = DispatchQueue(label: "io.github.hongyang413.clerk.voicememos.watch", qos: .utility)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete],
            queue: queue
        )

        source.setEventHandler { [weak self] in
            Task { [weak self] in
                await self?.scheduleDebouncedRescan()
            }
        }

        source.setCancelHandler {
            close(fd)
        }

        directorySource = source
        source.resume()
    }

    private func scheduleDebouncedRescan() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            try? await self?.rescan()
        }
    }

    public static func sha256Hex(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty {
                return false
            }
            hasher.update(data: chunk)
            return true
        }) {}

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
