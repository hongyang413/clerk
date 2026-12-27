import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
public final class RecordingAudioPlayer: NSObject, AVAudioPlayerDelegate {
    public enum PlaybackOrigin: Equatable, Sendable {
        case rawList
        case previewWindow(recordingID: String)
    }

    public var activeRecordingID: String?
    public var activeOrigin: PlaybackOrigin?
    public var isPlaying: Bool = false
    public var currentTime: TimeInterval = 0
    public var duration: TimeInterval = 0
    public var errorMessage: String?

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?

    public func togglePlayback(
        recordingID: String,
        primaryPath: String,
        fallbackURL: URL? = nil,
        origin: PlaybackOrigin = .rawList
    ) {
        if activeRecordingID == recordingID, let player {
            activeOrigin = origin
            if player.isPlaying {
                player.pause()
                isPlaying = false
                stopTimer()
            } else {
                player.play()
                isPlaying = true
                startTimer()
            }
            return
        }

        _ = loadAndPlay(
            recordingID: recordingID,
            primaryPath: primaryPath,
            fallbackURL: fallbackURL,
            initialTime: 0,
            origin: origin
        )
    }

    public func seekAndPlay(
        recordingID: String,
        primaryPath: String,
        fallbackURL: URL? = nil,
        to time: TimeInterval,
        origin: PlaybackOrigin
    ) {
        if activeRecordingID == recordingID, let player {
            let clamped = min(max(time, 0), max(duration, 0))
            player.currentTime = clamped
            currentTime = clamped
            activeOrigin = origin
            if !player.isPlaying {
                player.play()
            }
            isPlaying = true
            startTimer()
            return
        }

        _ = loadAndPlay(
            recordingID: recordingID,
            primaryPath: primaryPath,
            fallbackURL: fallbackURL,
            initialTime: time,
            origin: origin
        )
    }

    private func loadAndPlay(
        recordingID: String,
        primaryPath: String,
        fallbackURL: URL?,
        initialTime: TimeInterval,
        origin: PlaybackOrigin
    ) -> Bool {
        stop()

        let resolvedURL: URL?
        let primaryURL = URL(fileURLWithPath: primaryPath)
        if FileManager.default.fileExists(atPath: primaryURL.path) {
            resolvedURL = primaryURL
        } else if let fallbackURL, FileManager.default.fileExists(atPath: fallbackURL.path) {
            resolvedURL = fallbackURL
        } else {
            resolvedURL = nil
        }

        guard let url = resolvedURL else {
            activeRecordingID = recordingID
            activeOrigin = origin
            isPlaying = false
            currentTime = 0
            duration = 0
            errorMessage = "原音频文件不可用（可能已在语音备忘录中删除或尚未从 iCloud 下载）"
            return false
        }

        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            let clamped = min(max(initialTime, 0), max(newPlayer.duration, 0))
            newPlayer.currentTime = clamped
            player = newPlayer
            activeRecordingID = recordingID
            activeOrigin = origin
            duration = newPlayer.duration
            currentTime = clamped
            errorMessage = nil
            newPlayer.play()
            isPlaying = true
            startTimer()
            return true
        } catch {
            activeRecordingID = recordingID
            activeOrigin = origin
            isPlaying = false
            currentTime = 0
            duration = 0
            errorMessage = "无法播放音频：\(error.localizedDescription)"
            return false
        }
    }

    public func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(time, 0), duration)
        player.currentTime = clamped
        currentTime = clamped
    }

    public func stop() {
        stopTimer()
        player?.stop()
        player = nil
        activeRecordingID = nil
        activeOrigin = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        errorMessage = nil
    }

    public func stopIfPlaying(ids: [String]) {
        guard let activeRecordingID, ids.contains(activeRecordingID) else { return }
        stop()
    }

    public func stopIfOrigin(_ origin: PlaybackOrigin) {
        guard activeOrigin == origin else { return }
        stop()
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                self.isPlaying = player.isPlaying
                if !player.isPlaying {
                    self.stopTimer()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stopTimer()
            self.isPlaying = false
            self.currentTime = 0
            self.player?.currentTime = 0
        }
    }
}
