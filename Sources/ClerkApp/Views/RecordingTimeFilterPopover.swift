import ClerkCore
import SwiftUI

struct RecordingTimeFilterPopover: View {
    @Binding var selection: RecordingTimeFilter
    let availableMonths: [AvailableRecordingMonth]
    let recordingDays: Set<RecordingCalendarDay>
    let onDismiss: () -> Void

    @State private var displayedMonth: RecordingCalendarMonth
    @State private var isRangeMode: Bool = false
    @State private var pendingRangeStart: RecordingCalendarDay?

    private static let weekdayHeaders = ["日", "一", "二", "三", "四", "五", "六"]
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 7)

    private var today: RecordingCalendarDay {
        RecordingCalendarDay(date: Date())
    }

    private var currentMonth: RecordingCalendarMonth {
        RecordingCalendarMonth(date: Date())
    }

    init(
        selection: Binding<RecordingTimeFilter>,
        availableMonths: [AvailableRecordingMonth],
        recordingDays: Set<RecordingCalendarDay>,
        onDismiss: @escaping () -> Void
    ) {
        self._selection = selection
        self.availableMonths = availableMonths
        self.recordingDays = recordingDays
        self.onDismiss = onDismiss

        let initialMonth: RecordingCalendarMonth
        switch selection.wrappedValue {
        case let .month(month):
            initialMonth = month
        case let .day(day):
            initialMonth = day.monthValue
        case let .dateRange(start, _):
            initialMonth = start.monthValue
        default:
            initialMonth = RecordingCalendarMonth(date: Date())
        }
        self._displayedMonth = State(initialValue: initialMonth)
        if case .dateRange = selection.wrappedValue {
            self._isRangeMode = State(initialValue: true)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            leftSidebar
                .frame(width: 174)

            Divider()

            calendarPane
                .frame(maxWidth: .infinity)
        }
        .frame(width: ClerkDesign.Window.timeFilterPopoverWidth)
    }

    private var leftSidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快捷时段")
                    .font(ClerkDesign.Typography.helperTextMedium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)

                PopoverOptionRow(title: "全部时间", isSelected: selection == .all) {
                    applyPreset(.all)
                }
                PopoverOptionRow(title: "今天", isSelected: selection == .today) {
                    applyPreset(.today)
                }
                PopoverOptionRow(title: "最近 7 天", isSelected: selection == .last7Days) {
                    applyPreset(.last7Days)
                }
                PopoverOptionRow(title: "最近 30 天", isSelected: selection == .last30Days) {
                    applyPreset(.last30Days)
                }
                PopoverOptionRow(title: "今年 (\(currentMonth.year))", isSelected: selection == .thisYear) {
                    applyPreset(.thisYear)
                }
            }

            if !availableMonths.isEmpty {
                Divider()
                    .padding(.horizontal, 6)

                VStack(alignment: .leading, spacing: 2) {
                    Text("已有月份")
                        .font(ClerkDesign.Typography.helperTextMedium)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 2)

                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(availableMonths) { item in
                                PopoverOptionRow(
                                    title: item.month.displayTitle,
                                    count: item.count,
                                    isSelected: selection == .month(item.month)
                                ) {
                                    displayedMonth = item.month
                                    selection = .month(item.month)
                                    pendingRangeStart = nil
                                    onDismiss()
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 180)
                }
            }
        }
        .padding(12)
    }

    private func applyPreset(_ target: RecordingTimeFilter) {
        selection = target
        pendingRangeStart = nil
        if target == .today {
            displayedMonth = currentMonth
        }
        onDismiss()
    }

    private var calendarPane: some View {
        let leadingEmptyCount = displayedMonth.firstWeekdayOffset()
        let daysInMonth = displayedMonth.numberOfDays()

        return VStack(spacing: 10) {
            HStack(spacing: 6) {
                MonthNavButton(systemName: "chevron.left", helpText: "上个月") {
                    displayedMonth = displayedMonth.addingMonths(-1)
                }

                Spacer()

                Text(displayedMonth.displayTitle)
                    .font(ClerkDesign.Typography.popoverTitle)
                    .monospacedDigit()

                if displayedMonth != currentMonth {
                    Button("今") {
                        displayedMonth = currentMonth
                    }
                    .buttonStyle(.clerkSecondary)
                    .controlSize(.mini)
                    .help("回到本月")
                }

                Spacer()

                MonthNavButton(systemName: "chevron.right", helpText: "下个月") {
                    displayedMonth = displayedMonth.addingMonths(1)
                }
            }

            LazyVGrid(columns: Self.columns, spacing: 3) {
                ForEach(Self.weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(ClerkDesign.Typography.helperTextMedium)
                        .foregroundStyle(.secondary)
                        .frame(height: 22)
                }

                ForEach(0 ..< leadingEmptyCount, id: \.self) { idx in
                    Color.clear
                        .frame(height: 32)
                        .id("empty-\(displayedMonth.id)-\(idx)")
                }

                ForEach(1 ... daysInMonth, id: \.self) { dayNumber in
                    let day = RecordingCalendarDay(
                        year: displayedMonth.year,
                        month: displayedMonth.month,
                        day: dayNumber
                    )
                    CalendarDayCellView(
                        day: day,
                        hasRecording: recordingDays.contains(day),
                        isToday: day == today,
                        isEndpoint: isSelectedEndpoint(day),
                        isInRange: isDayInsideActiveRange(day)
                    ) {
                        handleDayTap(day)
                    }
                }
            }

            Spacer(minLength: 4)

            Divider()

            HStack(spacing: 8) {
                if let pendingRangeStart {
                    Text("已选起点 \(pendingRangeStart.shortLabel)，请点终点")
                        .font(ClerkDesign.Typography.helperText)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 5, height: 5)
                        Text("当日有录音")
                            .font(ClerkDesign.Typography.helperText)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button(isRangeMode ? "取消区间" : "选日期区间") {
                    isRangeMode.toggle()
                    pendingRangeStart = nil
                }
                .buttonStyle(.clerkSecondary(isActive: isRangeMode))
                .controlSize(.mini)
            }
        }
        .padding(14)
    }

    private func isSelectedEndpoint(_ day: RecordingCalendarDay) -> Bool {
        if let pendingRangeStart, pendingRangeStart == day {
            return true
        }
        switch selection {
        case let .day(selectedDay):
            return selectedDay == day
        case let .dateRange(start, end):
            return day == start || day == end
        default:
            return false
        }
    }

    private func isDayInsideActiveRange(_ day: RecordingCalendarDay) -> Bool {
        guard case let .dateRange(start, end) = selection else { return false }
        let lower = min(start, end)
        let upper = max(start, end)
        return day > lower && day < upper
    }

    private func handleDayTap(_ day: RecordingCalendarDay) {
        if isRangeMode {
            if let start = pendingRangeStart {
                let lower = min(start, day)
                let upper = max(start, day)
                selection = (lower == upper) ? .day(lower) : .dateRange(start: lower, end: upper)
                pendingRangeStart = nil
                onDismiss()
            } else {
                pendingRangeStart = day
            }
        } else {
            selection = .day(day)
            pendingRangeStart = nil
            onDismiss()
        }
    }
}

private struct PopoverOptionRow: View {
    let title: String
    var count: Int?
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var fillColor: Color {
        if isSelected {
            return Color.accentColor.opacity(isHovered ? 0.20 : 0.14)
        }
        if isHovered {
            return Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055)
        }
        return .clear
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(isSelected ? ClerkDesign.Typography.popoverItemSelected : ClerkDesign.Typography.popoverItem)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if let count {
                    Text("\(count)")
                        .font(ClerkDesign.Typography.cardMeta)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .monospacedDigit()
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ClerkDesign.Radius.calendarCell, style: .continuous)
                    .fill(fillColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: ClerkDesign.Radius.calendarCell, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .pointingHandCursor()
    }
}

private struct MonthNavButton: View {
    let systemName: String
    let helpText: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: ClerkDesign.Radius.controlSmall, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .pointingHandCursor()
    }
}

private struct CalendarDayCellView: View {
    let day: RecordingCalendarDay
    let hasRecording: Bool
    let isToday: Bool
    let isEndpoint: Bool
    let isInRange: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var foregroundColor: Color {
        if isEndpoint { return .white }
        if isToday { return .accentColor }
        return hasRecording ? .primary : .secondary.opacity(0.65)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ClerkDesign.Radius.calendarCell, style: .continuous)
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(day.day)")
                    .font((isEndpoint || isToday || hasRecording) ? ClerkDesign.Typography.calendarDayEmphasized : ClerkDesign.Typography.calendarDay)
                    .monospacedDigit()
                    .foregroundStyle(foregroundColor)

                Circle()
                    .fill(hasRecording ? (isEndpoint ? Color.white : Color.accentColor) : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background {
                if isEndpoint {
                    shape.fill(Color.accentColor)
                } else if isInRange {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(isHovered ? 0.24 : 0.16))
                } else if isToday {
                    shape
                        .fill(isHovered ? Color.accentColor.opacity(0.10) : Color.clear)
                        .overlay(shape.stroke(Color.accentColor.opacity(0.85), lineWidth: 1))
                } else if isHovered {
                    shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .pointingHandCursor()
        .accessibilityLabel("\(day.year)年\(day.month)月\(day.day)日\(hasRecording ? "，有录音" : "")")
    }
}
