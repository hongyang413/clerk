import AVFoundation
import ClerkCore
import CoreMedia
import Foundation

public enum AudioNormalizerError: Error, Sendable, Equatable, LocalizedError {
    case missingAudioTrack(String)
    case unreadableAsset(String)
    case readerFailed(String)
    case bufferConversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .missingAudioTrack(path):
            return "No audio track found in \(path)"
        case let .unreadableAsset(path):
            return "Asset is not readable: \(path)"
        case let .readerFailed(message):
            return "AVAssetReader failed: \(message)"
        case let .bufferConversionFailed(message):
            return "Audio buffer conversion failed: \(message)"
        }
    }
}

/// Native `AVFoundation` audio normalizer that converts input audio (`.m4a`, `.wav`, etc.)
/// into 16 kHz, mono, 16-bit signed integer PCM WAV without external `ffmpeg`.
public struct AVAudioNormalizer: AudioNormalizer, Sendable {
    public init() {}

    public static func defaultStagingDirectory() -> URL {
        ClerkPaths.defaultStagingDirectory
    }

    public func stagingURL(for recordingID: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? Self.defaultStagingDirectory()
        return dir.appendingPathComponent("\(recordingID).wav")
    }

    public func cleanupStagingFile(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    public func cleanupStagingDirectory(_ directory: URL? = nil) {
        let dir = directory ?? Self.defaultStagingDirectory()
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        for url in contents where url.pathExtension.lowercased() == "wav" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func normalize(sourceURL: URL, outputURL: URL) async throws -> Double {
        let asset = AVURLAsset(url: sourceURL, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
        ])

        let isReadable = try await asset.load(.isReadable)
        guard isReadable else {
            throw AudioNormalizerError.unreadableAsset(sourceURL.path)
        }

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw AudioNormalizerError.missingAudioTrack(sourceURL.path)
        }

        let assetDuration = try await asset.load(.duration).seconds

        let parentDir = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: outputSettings)
        readerOutput.alwaysCopiesSampleData = false

        guard reader.canAdd(readerOutput) else {
            throw AudioNormalizerError.readerFailed("Cannot add AVAssetReaderAudioMixOutput")
        }
        reader.add(readerOutput)

        guard reader.startReading() else {
            let reason = reader.error?.localizedDescription ?? "Unknown startReading failure"
            throw AudioNormalizerError.readerFailed(reason)
        }

        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: outputSettings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        let processingFormat = outputFile.processingFormat
        var totalFramesWritten: AVAudioFramePosition = 0

        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()

            let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
            guard frameCount > 0 else { continue }

            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: processingFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
            ) else {
                throw AudioNormalizerError.bufferConversionFailed("Failed to allocate AVAudioPCMBuffer")
            }
            pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

            var blockBuffer: CMBlockBuffer?
            var audioBufferList = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil)
            )

            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: &audioBufferList,
                bufferListSize: MemoryLayout<AudioBufferList>.size,
                blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                blockBufferOut: &blockBuffer
            )

            guard status == noErr,
                  let sourcePtr = audioBufferList.mBuffers.mData,
                  let destChannel = pcmBuffer.int16ChannelData?[0]
            else {
                throw AudioNormalizerError.bufferConversionFailed("CMSampleBuffer copy failed with status \(status)")
            }

            let byteCount = min(Int(audioBufferList.mBuffers.mDataByteSize), frameCount * MemoryLayout<Int16>.size)
            memcpy(destChannel, sourcePtr, byteCount)

            try outputFile.write(from: pcmBuffer)
            totalFramesWritten += AVAudioFramePosition(frameCount)
        }

        if reader.status == .failed {
            let reason = reader.error?.localizedDescription ?? "Reader failed"
            throw AudioNormalizerError.readerFailed(reason)
        }

        let computedDuration = Double(totalFramesWritten) / 16_000.0
        return computedDuration > 0 ? computedDuration : assetDuration
    }
}
