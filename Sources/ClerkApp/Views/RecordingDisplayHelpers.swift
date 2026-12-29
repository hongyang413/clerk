import ClerkCore
import Foundation
import SwiftUI

enum RecordingDisplay {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static func stageLabel(for status: RecordingStatus) -> String {
        switch status {
        case .ignoredExisting: return "未处理"
        case .hidden: return "已隐藏"
        case .discovered: return "已发现"
        case .stabilizing: return "等待文件稳定"
        case .queued: return "排队中"
        case .decoding: return "解码中"
        case .transcribing: return "转写中"
        case .diarizing: return "说话人分离"
        case .aligning: return "对齐中"
        case .summarizing: return "AI 整理中"
        case .archiving: return "归档中"
        case .notifying: return "推送通知中"
        case .done: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }

    static func isInProgress(_ status: RecordingStatus) -> Bool {
        switch status {
        case .discovered, .stabilizing, .queued, .decoding, .transcribing,
             .diarizing, .aligning, .summarizing, .archiving, .notifying:
            return true
        case .ignoredExisting, .hidden, .done, .failed, .cancelled:
            return false
        }
    }

    static func statusColor(for status: RecordingStatus) -> Color {
        switch status {
        case .done:
            return .green
        case .failed:
            return .red
        case .ignoredExisting, .hidden, .cancelled:
            return .secondary
        default:
            return .accentColor
        }
    }

    static func rawTabBadge(for status: RecordingStatus) -> (label: String, color: Color) {
        switch status {
        case .ignoredExisting:
            return ("未处理", .secondary)
        case .done:
            return ("已处理 · 成功", .green)
        case .failed:
            return ("已处理 · 失败", .red)
        case .cancelled:
            return ("已取消", .secondary)
        case .hidden:
            return ("已隐藏", .secondary)
        default:
            return ("处理中 · \(stageLabel(for: status))", .accentColor)
        }
    }

    static func deliveryChannelLabel(_ channelID: String) -> String {
        switch channelID {
        case "local_markdown": return "本地"
        case LocalDirectoryArchive.channelID: return "本地目录"
        case "feishu_doc": return "飞书文档"
        case "feishu_bot_card": return "飞书消息"
        case "feishu_webhook": return "飞书 Webhook"
        default: return channelID
        }
    }

    static func formatDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    static func formatCardDate(_ date: Date) -> String {
        RecordingTimeOrganization.formatCardDateWithWeekday(date)
    }

    static func formatDuration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func formatSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
        } else if bytesPerSecond >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1024)
        }
        return String(format: "%.0f B/s", bytesPerSecond)
    }

    static func formatBytes(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "" }
        return bytes.formatted(.byteCount(style: .file))
    }
}
