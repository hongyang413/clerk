import AppKit
import Darwin
import Foundation

/// Checks Full Disk Access (FDA) status and opens the corresponding System Settings pane.
public struct PermissionManager: Sendable {
    private let voiceMemosDirectory: URL
    private let tccDatabaseURL: URL

    public init(
        voiceMemosDirectory: URL = VoiceMemosSource.defaultRecordingsDirectory,
        tccDatabaseURL: URL? = nil
    ) {
        self.voiceMemosDirectory = voiceMemosDirectory
        if let tccDatabaseURL {
            self.tccDatabaseURL = tccDatabaseURL
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.tccDatabaseURL = home
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent("com.apple.TCC", isDirectory: true)
                .appendingPathComponent("TCC.db")
        }
    }

    /// Returns `true` if the current process appears to have Full Disk Access.
    public func hasFullDiskAccess() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: voiceMemosDirectory.path) {
            do {
                _ = try fm.contentsOfDirectory(atPath: voiceMemosDirectory.path)
                return true
            } catch {
                return false
            }
        }

        // Fallback when Voice Memos directory does not exist yet: probe TCC.db read access.
        let fd = open(tccDatabaseURL.path, O_RDONLY)
        if fd >= 0 {
            close(fd)
            return true
        }
        return false
    }

    /// Returns `true` if `error` (or an underlying error in its chain) represents a macOS permission denial.
    public static func isPermissionDeniedError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 5 {
            if nsError.domain == NSCocoaErrorDomain &&
                (nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError) {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain &&
                (nsError.code == Int(EPERM) || nsError.code == Int(EACCES)) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// Opens System Settings -> Privacy & Security -> Full Disk Access.
    @MainActor
    public func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else {
            return
        }
        NSWorkspace.shared.open(url)
    }
}
