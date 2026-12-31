import Foundation

public final class LocalDirectoryArchive: ArchiveTarget, Sendable {
    public static let channelID = "local_directory_export"

    public let id = LocalDirectoryArchive.channelID
    public let displayName = "本地目录"
    public var requiresAISummary: Bool { true }

    public let targetDirectory: URL
    public let excludedArchiveRoot: URL?
    private let timeZone: TimeZone

    public init(
        targetDirectory: URL,
        excludedArchiveRoot: URL? = nil,
        timeZone: TimeZone = .current
    ) {
        self.targetDirectory = targetDirectory
        self.excludedArchiveRoot = excludedArchiveRoot
        self.timeZone = timeZone
    }

    public convenience init(
        targetDirectoryPath: String,
        excludedArchiveRootPath: String? = nil,
        timeZone: TimeZone = .current
    ) {
        let expandedTarget = (targetDirectoryPath as NSString).expandingTildeInPath
        let expandedExcluded: URL?
        if let excludedArchiveRootPath {
            let trimmed = excludedArchiveRootPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                expandedExcluded = nil
            } else {
                let expanded = (trimmed as NSString).expandingTildeInPath
                expandedExcluded = URL(fileURLWithPath: expanded, isDirectory: true)
            }
        } else {
            expandedExcluded = nil
        }
        self.init(
            targetDirectory: URL(fileURLWithPath: expandedTarget, isDirectory: true),
            excludedArchiveRoot: expandedExcluded,
            timeZone: timeZone
        )
    }

    // MARK: - Path Validation & Collision Handling

    public static func validateTargetPath(
        _ targetPath: String,
        againstArchiveRoot archiveRootPath: String
    ) -> String? {
        let trimmedTarget = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return "请先选择目标目录"
        }

        let expandedTarget = (trimmedTarget as NSString).expandingTildeInPath
        let targetURL = URL(fileURLWithPath: expandedTarget, isDirectory: true)

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), !isDir.boolValue {
            return "所选路径不是有效文件夹，请重新选择目录。"
        }

        let trimmedRoot = archiveRootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRoot.isEmpty {
            let expandedRoot = (trimmedRoot as NSString).expandingTildeInPath
            let rootURL = URL(fileURLWithPath: expandedRoot, isDirectory: true)
            if isSameOrSubdirectory(candidate: targetURL, of: rootURL) {
                return "目标目录不能与「通用 → 本地归档目录」相同或位于其子目录下，请选择其他外部目录。"
            }
        }

        return nil
    }

    public static func nextAvailableFileURL(in directory: URL, baseName: String) -> URL {
        let fm = FileManager.default
        let primary = directory.appendingPathComponent("\(baseName).md", isDirectory: false)
        if !fm.fileExists(atPath: primary.path) {
            return primary
        }
        for index in 2 ... 9999 {
            let candidate = directory.appendingPathComponent("\(baseName)_\(index).md", isDirectory: false)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let suffix = String(UUID().uuidString.prefix(8))
        return directory.appendingPathComponent("\(baseName)_\(suffix).md", isDirectory: false)
    }

    private static func isSameOrSubdirectory(candidate: URL, of root: URL) -> Bool {
        let pairs: [(String, String)] = [
            (normalizedPath(candidate.standardizedFileURL.path), normalizedPath(root.standardizedFileURL.path)),
            (normalizedPath(candidate.resolvingSymlinksInPath().path), normalizedPath(root.resolvingSymlinksInPath().path)),
        ]
        for (candPath, rootPath) in pairs {
            if candPath == rootPath {
                return true
            }
            let prefix = rootPath == "/" ? "/" : rootPath + "/"
            if candPath.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func normalizedPath(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    // MARK: - ArchiveTarget

    public func validateConfig() async throws {
        let rootPath = excludedArchiveRoot?.path ?? ""
        if let errorMessage = Self.validateTargetPath(targetDirectory.path, againstArchiveRoot: rootPath) {
            throw IntegrationError.invalidConfiguration(errorMessage)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        } catch {
            throw IntegrationError.invalidConfiguration("无法创建目标目录：\(error.localizedDescription)")
        }

        guard fm.isWritableFile(atPath: targetDirectory.path) else {
            throw IntegrationError.invalidConfiguration("目标目录不可写，请检查文件夹权限或磁盘状态。")
        }
    }

    public func archive(artifact: MeetingArtifact) async throws -> ArchiveRecord {
        guard artifact.hasAISummary else {
            throw IntegrationError.invalidConfiguration("该录音暂无 AI 会议总结，请先完成 AI 总结后再导出到本地目录")
        }

        try await validateConfig()

        let rawTitle = RecordingTitleHelper.preferredArchiveTitle(
            summaryTitle: artifact.title,
            sourceTitle: artifact.sourceTitle,
            recordedAt: artifact.recordedAt,
            timeZone: timeZone
        )
        let safeBaseName = LocalMarkdownArchive.sanitizeFilename(rawTitle, maxLength: 100)
        let fileURL = Self.nextAvailableFileURL(in: targetDirectory, baseName: safeBaseName)

        let renderer = LocalMarkdownArchive(baseDirectory: targetDirectory, timeZone: timeZone)
        let markdown = renderer.renderMarkdown(
            artifact: artifact,
            dialogueFilename: nil,
            includeDialogueFallbackNote: false
        )
        guard let data = markdown.data(using: .utf8) else {
            throw IntegrationError.invalidConfiguration("Failed to encode Markdown as UTF-8")
        }

        try data.write(to: fileURL, options: .atomic)

        return ArchiveRecord(
            targetID: id,
            title: artifact.title,
            location: fileURL.path,
            externalID: fileURL.lastPathComponent
        )
    }
}
