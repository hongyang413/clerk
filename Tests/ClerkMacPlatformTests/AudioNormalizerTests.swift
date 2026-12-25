import AVFoundation
import Foundation
import Testing
@testable import ClerkMacPlatform

@Suite("AudioNormalizer Tests")
struct AudioNormalizerTests {
    @Test("Normalizes stereo 44.1kHz audio to 16kHz mono 16-bit PCM WAV")
    func normalizesStereoAudioTo16kMonoWAV() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clerk_normalizer_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceURL = tempDir.appendingPathComponent("input_44k_stereo.wav")
        let outputURL = tempDir.appendingPathComponent("staging/output_16k_mono.wav")

        try AudioTestHelper.writeSineWaveWAV(
            to: sourceURL,
            sampleRate: 44_100,
            channels: 2,
            durationSeconds: 0.6
        )

        let normalizer = AVAudioNormalizer()
        let duration = try await normalizer.normalize(sourceURL: sourceURL, outputURL: outputURL)

        #expect(duration > 0.45 && duration < 0.75)
        #expect(FileManager.default.fileExists(atPath: outputURL.path))

        let outFile = try AVAudioFile(forReading: outputURL)
        #expect(outFile.fileFormat.sampleRate == 16_000)
        #expect(outFile.fileFormat.channelCount == 1)
        #expect((outFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) == 16)
        #expect((outFile.fileFormat.settings[AVLinearPCMIsFloatKey] as? Bool) == false)
        #expect(outFile.length > 7_000)

        normalizer.cleanupStagingFile(at: outputURL)
        #expect(!FileManager.default.fileExists(atPath: outputURL.path))
    }
}

enum AudioTestHelper {
    static func writeSineWaveWAV(
        to url: URL,
        sampleRate: Double,
        channels: AVAudioChannelCount,
        durationSeconds: Double
    ) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: channels,
            interleaved: false
        ) else {
            throw NSError(domain: "AudioTestHelper", code: 1)
        }

        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(domain: "AudioTestHelper", code: 2)
        }
        buffer.frameLength = frameCount

        if let channelData = buffer.floatChannelData {
            for ch in 0..<Int(channels) {
                for frame in 0..<Int(frameCount) {
                    let phase = 2.0 * Double.pi * 440.0 * Double(frame) / sampleRate
                    channelData[ch][frame] = Float(sin(phase) * 0.25)
                }
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
