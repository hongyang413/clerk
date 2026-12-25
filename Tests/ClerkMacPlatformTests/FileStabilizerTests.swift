import Foundation
import Testing
@testable import ClerkMacPlatform

@Suite("FileStabilizer Tests")
struct FileStabilizerTests {
    @Test("Stabilizes valid audio file and returns duration > 0")
    func stabilizesValidAudio() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_stabilizer_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let audioURL = tempDir.appendingPathComponent("sample.wav")
        try AudioTestHelper.writeSineWaveWAV(
            to: audioURL,
            sampleRate: 16_000,
            channels: 1,
            durationSeconds: 0.4
        )

        let stabilizer = FileStabilizer(
            requiredStableDuration: 0.15,
            pollInterval: 0.05,
            maxWaitDuration: 5.0
        )
        let info = try await stabilizer.waitUntilStable(url: audioURL)
        #expect(info.url == audioURL)
        #expect(info.durationSeconds > 0.3)
        #expect(info.fileSize > 0)
    }

    @Test("Throws unreadableAudio for non-audio file")
    func rejectsUnreadableAudio() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("not_audio_\(UUID().uuidString).m4a")
        try Data("not an audio file".utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let stabilizer = FileStabilizer(
            requiredStableDuration: 0.05,
            pollInterval: 0.02,
            maxWaitDuration: 2.0
        )
        await #expect(throws: FileStabilizerError.unreadableAudio(tempURL.path)) {
            _ = try await stabilizer.waitUntilStable(url: tempURL)
        }
    }

    @Test("Throws fileNotFound when file does not exist")
    func throwsForMissingFile() async {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing_\(UUID().uuidString).m4a")
        let stabilizer = FileStabilizer(requiredStableDuration: 0.1, pollInterval: 0.05, maxWaitDuration: 1.0)

        await #expect(throws: FileStabilizerError.fileNotFound(missingURL.path)) {
            _ = try await stabilizer.waitUntilStable(url: missingURL)
        }
    }
}
