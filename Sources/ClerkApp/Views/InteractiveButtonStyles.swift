import AppKit
import SwiftUI

// MARK: - Pointing Hand Cursor

@MainActor
private final class PointingHandCursorManager {
    static let shared = PointingHandCursorManager()
    private var activeTokens: Set<UUID> = []
    private var isPushed = false

    func setActive(_ active: Bool, token: UUID) {
        if active {
            activeTokens.insert(token)
        } else {
            activeTokens.remove(token)
        }
        let shouldShow = !activeTokens.isEmpty
        if shouldShow && !isPushed {
            NSCursor.pointingHand.push()
            isPushed = true
        } else if !shouldShow && isPushed {
            NSCursor.pop()
            isPushed = false
        }
    }

    static func cardAction(isIconOnly: Bool) -> ClerkControlMetrics {
        ClerkControlMetrics(
            font: ClerkDesign.Typography.cardAction,
            horizontalPadding: isIconOnly ? 8 : 11,
            verticalPadding: 4.5,
            minHeight: ClerkDesign.Spacing.cardActionHeight,
            cornerRadius: ClerkDesign.Radius.cardAction
        )
    }
}

private struct PointingHandCursorModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let active: Bool
    @State private var token = UUID()
    @State private var isHovered = false

    private var shouldShowPointer: Bool {
        active && isEnabled
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(shouldShowPointer ? .link : .default)
        } else {
            content
                .onHover { hovering in
                    isHovered = hovering
                    PointingHandCursorManager.shared.setActive(hovering && shouldShowPointer, token: token)
                }
                .onChange(of: shouldShowPointer) { _, allowed in
                    PointingHandCursorManager.shared.setActive(isHovered && allowed, token: token)
                }
                .onDisappear {
                    isHovered = false
                    PointingHandCursorManager.shared.setActive(false, token: token)
                }
        }
    }

    static func cardAction(isIconOnly: Bool) -> ClerkControlMetrics {
        ClerkControlMetrics(
            font: ClerkDesign.Typography.cardAction,
            horizontalPadding: isIconOnly ? 8 : 11,
            verticalPadding: 4.5,
            minHeight: ClerkDesign.Spacing.cardActionHeight,
            cornerRadius: ClerkDesign.Radius.cardAction
        )
    }
}

extension View {
    /// Shows a pointing-hand cursor when enabled and active (uses native `pointerStyle` on macOS 15+).
    func pointingHandCursor(_ active: Bool = true) -> some View {
        modifier(PointingHandCursorModifier(active: active))
    }
}

// MARK: - Control Metrics

private struct ClerkControlMetrics {
    let font: Font
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let minHeight: CGFloat
    let cornerRadius: CGFloat

    static func resolve(for controlSize: ControlSize, isIconOnly: Bool) -> ClerkControlMetrics {
        switch controlSize {
        case .mini:
            return ClerkControlMetrics(
                font: .system(size: 11, weight: .medium),
                horizontalPadding: isIconOnly ? 5.5 : 8,
                verticalPadding: 2.5,
                minHeight: 20,
                cornerRadius: ClerkDesign.Radius.controlMini
            )
        case .small:
            return ClerkControlMetrics(
                font: .system(size: 12, weight: .medium),
                horizontalPadding: isIconOnly ? 6.5 : 10,
                verticalPadding: 3,
                minHeight: 25,
                cornerRadius: ClerkDesign.Radius.controlSmall
            )
        case .large, .extraLarge:
            return ClerkControlMetrics(
                font: .system(size: 14, weight: .semibold),
                horizontalPadding: isIconOnly ? 10 : 16,
                verticalPadding: 7,
                minHeight: 34,
                cornerRadius: 8.5
            )
        case .regular:
            fallthrough
        @unknown default:
            return ClerkControlMetrics(
                font: .system(size: 13, weight: .medium),
                horizontalPadding: isIconOnly ? 8 : 13,
                verticalPadding: 5,
                minHeight: ClerkDesign.Spacing.toolbarHeight,
                cornerRadius: ClerkDesign.Radius.control
            )
        }
    }

    static func cardAction(isIconOnly: Bool) -> ClerkControlMetrics {
        ClerkControlMetrics(
            font: ClerkDesign.Typography.cardAction,
            horizontalPadding: isIconOnly ? 8 : 11,
            verticalPadding: 4.5,
            minHeight: ClerkDesign.Spacing.cardActionHeight,
            cornerRadius: ClerkDesign.Radius.cardAction
        )
    }
}

// MARK: - Primary Button Style

struct ClerkPrimaryButtonStyle: ButtonStyle {
    var isCardAction: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        ClerkPrimaryButtonBody(configuration: configuration, isCardAction: isCardAction)
    }
}

private struct ClerkPrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isCardAction: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var baseColor: Color {
        configuration.role == .destructive ? .red : .accentColor
    }

    private var showHover: Bool {
        isEnabled && isHovered
    }

    var body: some View {
        let metrics = isCardAction
            ? ClerkControlMetrics.cardAction(isIconOnly: false)
            : ClerkControlMetrics.resolve(for: controlSize, isIconOnly: false)
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)

        configuration.label
            .font(metrics.font)
            .lineLimit(1)
            .foregroundStyle(isEnabled ? Color.white : Color.white.opacity(0.75))
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.vertical, metrics.verticalPadding)
            .frame(minHeight: metrics.minHeight)
            .background {
                ZStack {
                    shape.fill(isEnabled ? baseColor : baseColor.opacity(0.35))
                    if isEnabled && configuration.isPressed {
                        shape.fill(Color.black.opacity(0.14))
                    } else if showHover {
                        shape.fill(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.12))
                    }
                }
            }
            .overlay(
                shape.stroke(
                    isEnabled
                        ? (showHover ? baseColor.opacity(0.95) : Color.white.opacity(0.18))
                        : Color.clear,
                    lineWidth: 0.75
                )
            )
            .shadow(
                color: (showHover && !configuration.isPressed) ? baseColor.opacity(0.28) : Color.clear,
                radius: 3,
                x: 0,
                y: 1
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Secondary Button Style

struct ClerkSecondaryButtonStyle: ButtonStyle {
    var isIconOnly: Bool = false
    var isDestructive: Bool = false
    var isActive: Bool = false
    var isCardAction: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        ClerkSecondaryButtonBody(
            configuration: configuration,
            isIconOnly: isIconOnly,
            isDestructive: isDestructive,
            isActive: isActive,
            isCardAction: isCardAction
        )
    }
}

private struct ClerkSecondaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isIconOnly: Bool
    let isDestructive: Bool
    let isActive: Bool
    let isCardAction: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var foregroundColor: Color {
        if isActive {
            return .accentColor
        }
        if isDestructive {
            return .red
        }
        return .primary
    }

    private var fillColor: Color {
        if isActive {
            if isEnabled && configuration.isPressed {
                return Color.accentColor.opacity(0.28)
            }
            return Color.accentColor.opacity(showHover ? 0.21 : 0.14)
        }
        if isDestructive {
            if isEnabled && configuration.isPressed {
                return Color.red.opacity(colorScheme == .dark ? 0.30 : 0.18)
            }
            if showHover {
                return Color.red.opacity(colorScheme == .dark ? 0.22 : 0.12)
            }
            return neutralIdleFill
        }
        if isEnabled && configuration.isPressed {
            return colorScheme == .dark ? Color.white.opacity(0.20) : Color.primary.opacity(0.12)
        }
        if showHover {
            return isCardAction
                ? ClerkDesign.Surface.cardActionHoverFill(for: colorScheme)
                : (colorScheme == .dark ? Color.white.opacity(0.15) : Color.primary.opacity(0.075))
        }
        return neutralIdleFill
    }

    private var neutralIdleFill: Color {
        isCardAction
            ? ClerkDesign.Surface.cardActionFill(for: colorScheme)
            : ClerkDesign.Surface.controlFill(for: colorScheme)
    }

    private var borderColor: Color {
        if isActive {
            return Color.accentColor.opacity(showHover ? 0.55 : 0.38)
        }
        if isDestructive && showHover {
            return Color.red.opacity(0.45)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.28 : 0.22)
        }
        return isCardAction
            ? ClerkDesign.Surface.cardActionBorder(for: colorScheme)
            : ClerkDesign.Surface.controlBorder(for: colorScheme)
    }

    var body: some View {
        let metrics = isCardAction
            ? ClerkControlMetrics.cardAction(isIconOnly: isIconOnly)
            : ClerkControlMetrics.resolve(for: controlSize, isIconOnly: isIconOnly)
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)

        configuration.label
            .font(metrics.font)
            .lineLimit(1)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.vertical, metrics.verticalPadding)
            .frame(minHeight: metrics.minHeight)
            .background(shape.fill(fillColor))
            .overlay(shape.stroke(borderColor, lineWidth: 0.75))
            .shadow(
                color: (colorScheme == .light && isEnabled && !configuration.isPressed && !isActive && !isCardAction)
                    ? Color.black.opacity(0.05)
                    : Color.clear,
                radius: 0.5,
                x: 0,
                y: 0.5
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Subtle Icon Button Style

struct ClerkSubtleIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ClerkSubtleIconButtonBody(configuration: configuration)
    }
}

private struct ClerkSubtleIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var backgroundColor: Color {
        if isEnabled && configuration.isPressed {
            return Color.primary.opacity(0.16)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
        }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)

        configuration.label
            .foregroundStyle(showHover ? Color.primary : Color.secondary)
            .background(shape.fill(backgroundColor))
            .opacity(isEnabled ? 1.0 : 0.45)
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Link Button Style

struct ClerkLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ClerkLinkButtonBody(configuration: configuration)
    }
}

private struct ClerkLinkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var backgroundColor: Color {
        if isEnabled && configuration.isPressed {
            return Color.accentColor.opacity(0.18)
        }
        if showHover {
            return Color.accentColor.opacity(0.10)
        }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)

        configuration.label
            .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
            .underline(showHover)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(shape.fill(backgroundColor))
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .pointingHandCursor()
    }
}

// MARK: - Selectable Tab / Stepper Pill Button Style

struct ClerkSelectableTabButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ClerkSelectableTabButtonBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct ClerkSelectableTabButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var fillColor: Color {
        if isEnabled && configuration.isPressed {
            return Color.accentColor.opacity(isSelected ? 0.24 : 0.12)
        }
        if isSelected {
            return Color.accentColor.opacity(showHover ? 0.18 : 0.13)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06)
        }
        return .clear
    }

    private var borderColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.28)
        }
        if showHover {
            return Color.primary.opacity(0.10)
        }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        configuration.label
            .background(shape.fill(fillColor))
            .overlay(shape.stroke(borderColor, lineWidth: 0.75))
            .opacity(isEnabled ? 1.0 : (isSelected ? 1.0 : 0.55))
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Sidebar Navigation Button Style (Native Neutral Selection)

struct ClerkSidebarNavButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ClerkSidebarNavButtonBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct ClerkSidebarNavButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var fillColor: Color {
        if isEnabled && configuration.isPressed {
            return isSelected
                ? Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)
                : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        }
        if isSelected {
            return Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
        }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(shape.fill(fillColor))
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Segmented Control

struct ClerkSegmentedControl<Option: Hashable & Identifiable>: View {
    @Binding var selection: Option
    let options: [Option]
    let title: (Option) -> String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let trackShape = RoundedRectangle(cornerRadius: ClerkDesign.Radius.control, style: .continuous)
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .lineLimit(1)
                }
                .buttonStyle(ClerkSegmentButtonStyle(isSelected: isSelected))
            }
        }
        .padding(3)
        .background(
            trackShape.fill(Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.055))
        )
        .overlay(
            trackShape.stroke(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ClerkSegmentButtonStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        ClerkSegmentButtonBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct ClerkSegmentButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    private var fillColor: Color {
        if isSelected {
            return colorScheme == .dark
                ? Color.white.opacity(configuration.isPressed ? 0.22 : 0.18)
                : Color(nsColor: .controlBackgroundColor)
        }
        if isEnabled && configuration.isPressed {
            return Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
        }
        return .clear
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ClerkDesign.Radius.pillSegment, style: .continuous)
        configuration.label
            .font(ClerkDesign.Typography.toolbarControl.weight(isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? Color.primary : (showHover ? Color.primary : Color.secondary))
            .padding(.horizontal, 11)
            .padding(.vertical, 3.5)
            .frame(minHeight: 24)
            .background(shape.fill(fillColor))
            .shadow(
                color: isSelected
                    ? Color.black.opacity(colorScheme == .dark ? 0.25 : 0.10)
                    : Color.clear,
                radius: 1.5,
                x: 0,
                y: 0.75
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
            .pointingHandCursor()
    }
}

// MARK: - Selectable Card Modifier (Batch Mode Recording Cards)

private struct ClerkSelectableCardModifier: ViewModifier {
    let isInteractive: Bool
    let isSelected: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isInteractive && isHovered
    }

    private var fillColor: Color {
        if isSelected {
            return Color.accentColor.opacity(showHover ? 0.12 : 0.08)
        }
        if showHover {
            return ClerkDesign.Surface.cardHoverFill(for: colorScheme)
        }
        return ClerkDesign.Surface.cardFill(for: colorScheme)
    }

    private var strokeColor: Color {
        if isSelected {
            return Color.accentColor.opacity(showHover ? 0.80 : 0.60)
        }
        if showHover {
            return Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.14)
        }
        return ClerkDesign.Surface.cardBorder(for: colorScheme)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ClerkDesign.Radius.card, style: .continuous)
        content
            .background(fillColor, in: shape)
            .overlay(
                shape.strokeBorder(strokeColor, lineWidth: isSelected ? 1.5 : 0.75)
            )
            .shadow(
                color: (colorScheme == .light && !isSelected)
                    ? Color.black.opacity(0.05)
                    : Color.clear,
                radius: 2,
                x: 0,
                y: 1
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Disclosure Header Button

struct ClerkDisclosureHeader: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12)
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
            }
        }
        .buttonStyle(ClerkDisclosureHeaderButtonStyle())
    }
}

private struct ClerkDisclosureHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ClerkDisclosureHeaderButtonBody(configuration: configuration)
    }
}

private struct ClerkDisclosureHeaderButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var showHover: Bool {
        isEnabled && isHovered
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                shape.fill(
                    showHover
                        ? Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055)
                        : (isEnabled && configuration.isPressed ? Color.primary.opacity(0.11) : Color.clear)
                )
            )
            .opacity(isEnabled ? 1.0 : 0.45)
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Subtle Hover Icon Modifier (for Menu labels)

private struct ClerkSubtleHoverIconModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        content
            .padding(3)
            .background(
                shape.fill(
                    isHovered
                        ? Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
                        : Color.clear
                )
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

extension View {
    func clerkSelectableCard(isInteractive: Bool, isSelected: Bool) -> some View {
        modifier(ClerkSelectableCardModifier(isInteractive: isInteractive, isSelected: isSelected))
    }

    func clerkSubtleHoverIcon() -> some View {
        modifier(ClerkSubtleHoverIconModifier())
    }
}

// MARK: - ButtonStyle Shorthands

extension ButtonStyle where Self == ClerkPrimaryButtonStyle {
    static var clerkPrimary: ClerkPrimaryButtonStyle { ClerkPrimaryButtonStyle() }

    static func clerkPrimary(isCardAction: Bool) -> ClerkPrimaryButtonStyle {
        ClerkPrimaryButtonStyle(isCardAction: isCardAction)
    }
}

extension ButtonStyle where Self == ClerkSecondaryButtonStyle {
    static var clerkSecondary: ClerkSecondaryButtonStyle { ClerkSecondaryButtonStyle() }

    static func clerkSecondary(
        isIconOnly: Bool = false,
        isDestructive: Bool = false,
        isActive: Bool = false,
        isCardAction: Bool = false
    ) -> ClerkSecondaryButtonStyle {
        ClerkSecondaryButtonStyle(
            isIconOnly: isIconOnly,
            isDestructive: isDestructive,
            isActive: isActive,
            isCardAction: isCardAction
        )
    }
}

extension ButtonStyle where Self == ClerkSubtleIconButtonStyle {
    static var clerkSubtleIcon: ClerkSubtleIconButtonStyle { ClerkSubtleIconButtonStyle() }
}

extension ButtonStyle where Self == ClerkLinkButtonStyle {
    static var clerkLink: ClerkLinkButtonStyle { ClerkLinkButtonStyle() }
}

extension ButtonStyle where Self == ClerkSelectableTabButtonStyle {
    static func clerkSelectableTab(isSelected: Bool) -> ClerkSelectableTabButtonStyle {
        ClerkSelectableTabButtonStyle(isSelected: isSelected)
    }
}

extension ButtonStyle where Self == ClerkSidebarNavButtonStyle {
    static func clerkSidebarNav(isSelected: Bool) -> ClerkSidebarNavButtonStyle {
        ClerkSidebarNavButtonStyle(isSelected: isSelected)
    }
}
