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

    @Test("hasFullDiskAccess probes Voice Memos directory readability")
    func hasFullDiskAccessProbesVoiceMemosDirectoryReadability() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("clerk_fda_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
            try? fm.removeItem(at: tempDir)
        }

        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDir.path)
        let manager = PermissionManager(voiceMemosDirectory: tempDir)
        #expect(manager.hasFullDiskAccess())

        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tempDir.path)
            #expect(!manager.hasFullDiskAccess())
        }
    }
}
