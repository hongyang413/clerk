import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class RecordingAudioPlayer: NSObject, AVAudioPlayerDelegate {
    var activeRecordingID: String?
    var isPlaying: Bool = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var errorMessage: String?

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?

    func togglePlayback(recordingID: String, primaryPath: String, fallbackURL: URL? = nil) {
        if activeRecordingID == recordingID, let player {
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
            isPlaying = false
            currentTime = 0
            duration = 0
            errorMessage = "原音频文件不可用（可能已在语音备忘录中删除或尚未从 iCloud 下载）"
            return
        }

        do {
            let newPlayer = try AVAudioPlayer(contentsOf: url)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            activeRecordingID = recordingID
            duration = newPlayer.duration
            currentTime = 0
            errorMessage = nil
            newPlayer.play()
            isPlaying = true
            startTimer()
        } catch {
            activeRecordingID = recordingID
            isPlaying = false
            currentTime = 0
            duration = 0
            errorMessage = "无法播放音频：\(error.localizedDescription)"
        }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(time, 0), duration)
        player.currentTime = clamped
        currentTime = clamped
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        activeRecordingID = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        errorMessage = nil
    }

    func stopIfPlaying(ids: [String]) {
        guard let activeRecordingID, ids.contains(activeRecordingID) else { return }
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

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stopTimer()
            self.isPlaying = false
            self.currentTime = 0
            self.player?.currentTime = 0
        }
    }
}
