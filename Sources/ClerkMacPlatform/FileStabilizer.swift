import AVFoundation
import Foundation

public enum FileStabilizerError: Error, Sendable, Equatable, LocalizedError {
    case fileNotFound(String)
    case timeout(String)
    case unreadableAudio(String)
    case zeroDuration(String)

    public var errorDescription: String? {
        switch self {
        case let .fileNotFound(path):
            return "Audio file disappeared before stabilizing: \(path)"
        case let .timeout(path):
            return "Timed out waiting for audio file to stabilize: \(path)"
        case let .unreadableAudio(path):
            return "Audio file has no readable audio track: \(path)"
        case let .zeroDuration(path):
            return "Audio file has zero duration: \(path)"
        }
    }
}

public struct StabilizedFileInfo: Sendable, Equatable {
    public let url: URL
    public let durationSeconds: Double
    public let fileSize: UInt64
    public let modifiedAt: Date

    public init(url: URL, durationSeconds: Double, fileSize: UInt64, modifiedAt: Date) {
        self.url = url
        self.durationSeconds = durationSeconds
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }
}

/// Waits until an audio file's size and modification timestamp remain unchanged for a configurable
/// window, then verifies via `AVURLAsset` that it contains a readable audio track with `duration > 0`.
public struct FileStabilizer: Sendable {
    public let requiredStableDuration: TimeInterval
    public let pollInterval: TimeInterval
    public let maxWaitDuration: TimeInterval

    public init(
        requiredStableDuration: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.5,
        maxWaitDuration: TimeInterval = 300.0
    ) {
        self.requiredStableDuration = max(0, requiredStableDuration)
        self.pollInterval = max(0.05, pollInterval)
        self.maxWaitDuration = max(requiredStableDuration, maxWaitDuration)
    }

    public func waitUntilStable(url: URL) async throws -> StabilizedFileInfo {
        let startTime = Date()
        var lastSignature: (size: UInt64, mtime: Date)?
        var stableSince = Date()

        while true {
            try Task.checkCancellation()

            guard FileManager.default.fileExists(atPath: url.path) else {
                throw FileStabilizerError.fileNotFound(url.path)
            }

            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            let modifiedAt = (attributes[.modificationDate] as? Date) ?? Date.distantPast

            let now = Date()
            if let previous = lastSignature,
               previous.size == fileSize,
               abs(previous.mtime.timeIntervalSince(modifiedAt)) < 0.001,
               fileSize > 0
            {
                if now.timeIntervalSince(stableSince) >= requiredStableDuration {
                    let duration = try await validateAudioAsset(at: url)
                    return StabilizedFileInfo(
                        url: url,
                        durationSeconds: duration,
                        fileSize: fileSize,
                        modifiedAt: modifiedAt
                    )
                }
            } else {
                lastSignature = (fileSize, modifiedAt)
                stableSince = now
                if requiredStableDuration == 0, fileSize > 0 {
                    let duration = try await validateAudioAsset(at: url)
                    return StabilizedFileInfo(
                        url: url,
                        durationSeconds: duration,
                        fileSize: fileSize,
                        modifiedAt: modifiedAt
                    )
                }
            }

            if now.timeIntervalSince(startTime) >= maxWaitDuration {
                throw FileStabilizerError.timeout(url.path)
            }

            try await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
        }
    }

    private func validateAudioAsset(at url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
        ])
        let isReadable: Bool
        let audioTracks: [AVAssetTrack]
        let duration: CMTime
        do {
            isReadable = try await asset.load(.isReadable)
            guard isReadable else {
                throw FileStabilizerError.unreadableAudio(url.path)
            }
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !audioTracks.isEmpty else {
                throw FileStabilizerError.unreadableAudio(url.path)
            }
            duration = try await asset.load(.duration)
        } catch let error as FileStabilizerError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FileStabilizerError.unreadableAudio(url.path)
        }

        let seconds = duration.seconds
        guard seconds.isFinite && seconds > 0 else {
            throw FileStabilizerError.zeroDuration(url.path)
        }

        return seconds
    }
}
