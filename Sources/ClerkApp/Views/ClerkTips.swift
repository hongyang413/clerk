import SwiftUI

/// Lightweight click-to-open macOS native info tip popover (`info.circle`).
/// Use for explaining what a setting does, its scope, and any boundaries or risks
/// without cluttering forms with multi-line grey helper paragraphs.
struct ClerkInfoTip: View {
    let title: String
    let summary: String
    var detail: String? = nil
    var caution: String? = nil
    var badge: String? = nil

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 12.5, weight: .regular))
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.clerkSubtleIcon)
        .help("查看「\(title)」说明")
        .accessibilityLabel("\(title) 说明")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }

                    Spacer(minLength: 0)
                }

                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let caution, !caution.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text(caution)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(width: 290, alignment: .leading)
        }
    }
}

/// Inline setting label paired with a `ClerkInfoTip` popover button.
struct ClerkLabelWithTip: View {
    let title: String
    var tipTitle: String? = nil
    let summary: String
    var detail: String? = nil
    var caution: String? = nil
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            ClerkInfoTip(
                title: tipTitle ?? title,
                summary: summary,
                detail: detail,
                caution: caution,
                badge: badge
            )
        }
    }
}

/// Compact inline banner reserved for prerequisites or safety warnings that users
/// must see immediately without opening a popover.
struct ClerkInlineTipBanner: View {
    enum Tone {
        case info
        case warning
        case success

        var symbolName: String {
            switch self {
            case .info: return "info.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .success: return "checkmark.circle.fill"
            }
        }

        var tintColor: Color {
            switch self {
            case .info: return .accentColor
            case .warning: return .orange
            case .success: return .green
            }
        }
    }

    var tone: Tone = .info
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: tone.symbolName)
                .font(.callout)
                .foregroundStyle(tone.tintColor)

            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(tone.tintColor.opacity(0.08), in: shape)
        .overlay(
            shape.strokeBorder(tone.tintColor.opacity(0.20), lineWidth: 1)
        )
    }
}
