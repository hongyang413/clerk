import AppKit
import SwiftUI

enum ClerkDesign {
    enum Window {
        static let defaultSize = NSSize(width: 1080, height: 720)
        static let minSize = NSSize(width: 880, height: 580)
        static let sidebarMin: CGFloat = 205
        static let sidebarIdeal: CGFloat = 224
        static let sidebarMax: CGFloat = 260
        static let statusPopoverWidth: CGFloat = 320
        static let timeFilterPopoverWidth: CGFloat = 476
    }

    enum Radius {
        static let card: CGFloat = 12
        static let control: CGFloat = 8
        static let controlSmall: CGFloat = 6.5
        static let cardAction: CGFloat = 7
        static let controlMini: CGFloat = 5
        static let pillSegment: CGFloat = 6
        static let calendarCell: CGFloat = 7
    }

    enum Spacing {
        static let pageHorizontal: CGFloat = 18
        static let sectionGap: CGFloat = 18
        static let cardGap: CGFloat = 10
        static let cardPaddingHorizontal: CGFloat = 15
        static let cardPaddingVertical: CGFloat = 13
        static let cardActionHeight: CGFloat = 28
        static let cardActionSpacing: CGFloat = 7
        static let toolbarHeight: CGFloat = 30
    }

    enum Typography {
        static let cardTitle = Font.system(size: 14.5, weight: .semibold)
        static let cardMeta = Font.system(size: 12, weight: .regular)
        static let cardBadge = Font.system(size: 11, weight: .semibold)
        static let cardAction = Font.system(size: 12.5, weight: .medium)
        static let sectionHeader = Font.system(size: 13, weight: .semibold)
        static let sectionCount = Font.system(size: 12, weight: .regular)
        static let toolbarControl = Font.system(size: 12.5, weight: .medium)
        static let sidebarItem = Font.system(size: 13.5, weight: .regular)
        static let sidebarItemSelected = Font.system(size: 13.5, weight: .semibold)
        static let sidebarStatusLabel = Font.system(size: 12.5, weight: .medium)
        static let sidebarStatusPill = Font.system(size: 11, weight: .semibold)
        static let helperText = Font.system(size: 11.5, weight: .regular)
        static let helperTextMedium = Font.system(size: 11.5, weight: .medium)
        static let popoverTitle = Font.system(size: 13.5, weight: .semibold)
        static let popoverItem = Font.system(size: 13, weight: .regular)
        static let popoverItemSelected = Font.system(size: 13, weight: .semibold)
        static let calendarDay = Font.system(size: 12.5, weight: .regular)
        static let calendarDayEmphasized = Font.system(size: 12.5, weight: .semibold)
        static let statusPopoverTitle = Font.system(size: 13, weight: .medium)
        static let statusPopoverMeta = Font.system(size: 11, weight: .regular)
        static let windowTitlePrefix = Font.system(size: 13.5, weight: .medium)
        static let windowTitle = Font.system(size: 13.5, weight: .semibold)
    }

    enum Surface {
        static func sidebarBackground(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(red: 0.125, green: 0.130, blue: 0.142)
                : Color(red: 0.941, green: 0.949, blue: 0.961)
        }

        static func splitDivider(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.09)
                : Color.black.opacity(0.08)
        }

        static func toolbarBackground(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(nsColor: .windowBackgroundColor)
                : Color(nsColor: .controlBackgroundColor)
        }

        static func canvasBackground(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color(nsColor: .windowBackgroundColor)
                : Color(red: 0.969, green: 0.973, blue: 0.980)
        }

        static func stickyHeaderScrim(for colorScheme: ColorScheme) -> Color {
            canvasBackground(for: colorScheme).opacity(colorScheme == .dark ? 0.86 : 0.90)
        }

        static func cardFill(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.055)
                : Color(nsColor: .controlBackgroundColor)
        }

        static func cardBorder(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.11)
                : Color.primary.opacity(0.085)
        }

        static func cardHoverFill(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.085)
                : Color.primary.opacity(0.03)
        }

        static func controlFill(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.075)
                : Color(nsColor: .controlBackgroundColor)
        }

        static func controlBorder(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.primary.opacity(0.12)
        }

        static func cardActionFill(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.08)
                : Color(red: 0.961, green: 0.965, blue: 0.973)
        }

        static func cardActionHoverFill(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.15)
                : Color.primary.opacity(0.08)
        }

        static func cardActionBorder(for colorScheme: ColorScheme) -> Color {
            colorScheme == .dark
                ? Color.white.opacity(0.14)
                : Color.primary.opacity(0.11)
        }

        static func cardMetaPrimary(for colorScheme: ColorScheme) -> Color {
            Color.primary.opacity(colorScheme == .dark ? 0.78 : 0.72)
        }
    }
}
