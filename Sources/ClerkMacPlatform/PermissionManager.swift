import AppKit
import Darwin
import Foundation

/// Tri-state Full Disk Access (FDA) detection result.
public enum FullDiskAccessStatus: String, Equatable, Sendable {
    case granted
    case denied
    case indeterminate
}

/// Accessibility state of Apple Voice Memos' local recordings directory.
public enum VoiceMemosDirectoryStatus: String, Equatable, Sendable {
    case accessible
    case permissionDenied
    case notFound
}

/// Structured outcome of probing Full Disk Access and the Voice Memos directory.
public struct PermissionCheckResult: Equatable, Sendable {
    public let fullDiskAccess: FullDiskAccessStatus
    public let voiceMemosDirectory: VoiceMemosDirectoryStatus
    public let matchedProbePath: String?

    public init(
        fullDiskAccess: FullDiskAccessStatus,
        voiceMemosDirectory: VoiceMemosDirectoryStatus,
        matchedProbePath: String? = nil
    ) {
        self.fullDiskAccess = fullDiskAccess
        self.voiceMemosDirectory = voiceMemosDirectory
        self.matchedProbePath = matchedProbePath
    }
}

/// A filesystem target probed using POSIX calls to detect Full Disk Access without prompting.
public struct ProbeTarget: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case file
        case directory
    }

    public let url: URL
    public let kind: Kind

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

/// Checks Full Disk Access (FDA) status and opens the corresponding System Settings pane.
public struct PermissionManager: Sendable {
    private enum POSIXProbeOutcome: Equatable {
        case accessible
        case denied
        case notFound
    }

    private let voiceMemosDirectory: URL
    private let fallbackProbes: [ProbeTarget]

    public init(
        voiceMemosDirectory: URL = VoiceMemosSource.defaultRecordingsDirectory,
        fallbackProbes: [ProbeTarget]? = nil
    ) {
        self.voiceMemosDirectory = voiceMemosDirectory
        self.fallbackProbes = fallbackProbes ?? Self.defaultFallbackProbes()
    }

    /// Default FDA-protected, non-SIP-blocked, dialog-free probe chain (never touches `TCC.db`).
    public static func defaultFallbackProbes(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [ProbeTarget] {
        let library = homeDirectory.appendingPathComponent("Library", isDirectory: true)
        return [
            ProbeTarget(
                url: URL(fileURLWithPath: "/Library/Preferences/com.apple.TimeMachine.plist"),
                kind: .file
            ),
            ProbeTarget(
                url: library.appendingPathComponent("Safari", isDirectory: true),
                kind: .directory
            ),
            ProbeTarget(
                url: library.appendingPathComponent("Mail", isDirectory: true),
                kind: .directory
            ),
            ProbeTarget(
                url: library.appendingPathComponent("Messages", isDirectory: true),
                kind: .directory
            ),
        ]
    }

    /// Performs a tri-state POSIX probe of the Voice Memos directory and fallback FDA paths.
    public func checkStatus() -> PermissionCheckResult {
        switch Self.probe(ProbeTarget(url: voiceMemosDirectory, kind: .directory)) {
        case .accessible:
            return PermissionCheckResult(
                fullDiskAccess: .granted,
                voiceMemosDirectory: .accessible,
                matchedProbePath: voiceMemosDirectory.path
            )
        case .denied:
            return PermissionCheckResult(
                fullDiskAccess: .denied,
                voiceMemosDirectory: .permissionDenied,
                matchedProbePath: voiceMemosDirectory.path
            )
        case .notFound:
            var firstDeniedPath: String?
            for target in fallbackProbes {
                switch Self.probe(target) {
                case .accessible:
                    return PermissionCheckResult(
                        fullDiskAccess: .granted,
                        voiceMemosDirectory: .notFound,
                        matchedProbePath: target.url.path
                    )
                case .denied:
                    if firstDeniedPath == nil {
                        firstDeniedPath = target.url.path
                    }
                case .notFound:
                    continue
                }
            }

            if let firstDeniedPath {
                return PermissionCheckResult(
                    fullDiskAccess: .denied,
                    voiceMemosDirectory: .notFound,
                    matchedProbePath: firstDeniedPath
                )
            }

            return PermissionCheckResult(
                fullDiskAccess: .indeterminate,
                voiceMemosDirectory: .notFound,
                matchedProbePath: nil
            )
        }
    }

    /// Returns `true` if the current process appears to have Full Disk Access.
    public func hasFullDiskAccess() -> Bool {
        checkStatus().fullDiskAccess == .granted
    }

    private static func probe(_ target: ProbeTarget) -> POSIXProbeOutcome {
        let path = target.url.path
        switch target.kind {
        case .directory:
            guard let dir = opendir(path) else {
                return classifyErrno(errno)
            }
            closedir(dir)
            return .accessible
        case .file:
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return .accessible
            }
            return classifyErrno(errno)
        }
    }

    private static func classifyErrno(_ code: Int32) -> POSIXProbeOutcome {
        switch code {
        case ENOENT, ENOTDIR:
            return .notFound
        case EPERM, EACCES:
            return .denied
        default:
            return .denied
        }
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
