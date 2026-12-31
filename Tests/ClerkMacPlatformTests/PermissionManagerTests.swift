import Darwin
import Foundation
import Testing
@testable import ClerkMacPlatform

@Suite("PermissionManager Tests")
struct PermissionManagerTests {
    @Test("isPermissionDeniedError recognizes Cocoa, POSIX, and underlying permission errors")
    func isPermissionDeniedErrorRecognizesCocoaPOSIXAndUnderlyingErrors() {
        #expect(PermissionManager.isPermissionDeniedError(CocoaError(.fileReadNoPermission)))
        #expect(PermissionManager.isPermissionDeniedError(CocoaError(.fileWriteNoPermission)))
        #expect(PermissionManager.isPermissionDeniedError(POSIXError(.EPERM)))
        #expect(PermissionManager.isPermissionDeniedError(POSIXError(.EACCES)))

        let underlying = POSIXError(.EPERM) as NSError
        let wrapped = NSError(
            domain: "io.github.hongyang413.clerk.test",
            code: 42,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )
        #expect(PermissionManager.isPermissionDeniedError(wrapped))

        #expect(!PermissionManager.isPermissionDeniedError(CocoaError(.fileNoSuchFile)))
        #expect(!PermissionManager.isPermissionDeniedError(POSIXError(.ENOENT)))
        let generic = NSError(domain: "io.github.hongyang413.clerk.test", code: 1)
        #expect(!PermissionManager.isPermissionDeniedError(generic))
    }

    @Test("defaultFallbackProbes does not touch TCC.db")
    func defaultFallbackProbesExcludesTCCDatabase() {
        let probes = PermissionManager.defaultFallbackProbes()
        #expect(!probes.isEmpty)
        #expect(!probes.contains { $0.url.path.contains("TCC.db") })
        #expect(probes.first?.url.path == "/Library/Preferences/com.apple.TimeMachine.plist")
    }

    @Test("checkStatus distinguishes accessible, denied, fallback granted, fallback denied, and indeterminate")
    func checkStatusHandlesTriStateAndFallbackProbes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("clerk_fda_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            let writable = [root.path,
                            root.appendingPathComponent("voice").path,
                            root.appendingPathComponent("denied_dir").path]
            for path in writable {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            }
            try? fm.removeItem(at: root)
        }

        let voiceDir = root.appendingPathComponent("voice", isDirectory: true)
        let missingVoice = root.appendingPathComponent("missing_voice", isDirectory: true)
        let missingProbe = ProbeTarget(url: root.appendingPathComponent("missing_file.plist"), kind: .file)
        let readableFile = root.appendingPathComponent("readable.plist")
        let deniedDir = root.appendingPathComponent("denied_dir", isDirectory: true)

        try fm.createDirectory(at: voiceDir, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: readableFile)
        try fm.createDirectory(at: deniedDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: voiceDir.path)

        // 1. Voice Memos directory exists and is readable -> granted + accessible
        let accessibleResult = PermissionManager(voiceMemosDirectory: voiceDir, fallbackProbes: []).checkStatus()
        #expect(accessibleResult.fullDiskAccess == .granted)
        #expect(accessibleResult.voiceMemosDirectory == .accessible)
        #expect(accessibleResult.matchedProbePath == voiceDir.path)
        #expect(PermissionManager(voiceMemosDirectory: voiceDir, fallbackProbes: []).hasFullDiskAccess())

        // 2. Voice Memos directory missing + fallback chain skips ENOENT and hits readable file -> granted + notFound
        let fallbackGranted = PermissionManager(
            voiceMemosDirectory: missingVoice,
            fallbackProbes: [missingProbe, ProbeTarget(url: readableFile, kind: .file)]
        ).checkStatus()
        #expect(fallbackGranted.fullDiskAccess == .granted)
        #expect(fallbackGranted.voiceMemosDirectory == .notFound)
        #expect(fallbackGranted.matchedProbePath == readableFile.path)

        // 3. Voice Memos directory missing + all fallback probes ENOENT -> indeterminate + notFound
        let indeterminate = PermissionManager(
            voiceMemosDirectory: missingVoice,
            fallbackProbes: [missingProbe]
        ).checkStatus()
        #expect(indeterminate.fullDiskAccess == .indeterminate)
        #expect(indeterminate.voiceMemosDirectory == .notFound)
        #expect(indeterminate.matchedProbePath == nil)

        if geteuid() != 0 {
            // 4. Voice Memos directory exists but denied -> denied + permissionDenied
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: voiceDir.path)
            let deniedVoice = PermissionManager(voiceMemosDirectory: voiceDir, fallbackProbes: []).checkStatus()
            #expect(deniedVoice.fullDiskAccess == .denied)
            #expect(deniedVoice.voiceMemosDirectory == .permissionDenied)
            #expect(deniedVoice.matchedProbePath == voiceDir.path)

            // 5. Voice Memos directory missing + fallback denied -> denied + notFound
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedDir.path)
            let deniedFallback = PermissionManager(
                voiceMemosDirectory: missingVoice,
                fallbackProbes: [missingProbe, ProbeTarget(url: deniedDir, kind: .directory)]
            ).checkStatus()
            #expect(deniedFallback.fullDiskAccess == .denied)
            #expect(deniedFallback.voiceMemosDirectory == .notFound)
            #expect(deniedFallback.matchedProbePath == deniedDir.path)
        }
    }
}
