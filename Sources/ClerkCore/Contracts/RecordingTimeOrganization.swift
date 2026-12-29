import Foundation

public struct RecordingCalendarDay: Hashable, Comparable, Sendable {
    public let year: Int
    public let month: Int
    public let day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(date: Date, calendar: Calendar = .current) {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        self.year = components.year ?? 1970
        self.month = components.month ?? 1
        self.day = components.day ?? 1
    }

    public var monthValue: RecordingCalendarMonth {
        RecordingCalendarMonth(year: year, month: month)
    }

    public var monthKey: String {
        monthValue.id
    }

    public var shortLabel: String {
        "\(month)月\(day)日"
    }

    public var compactNumericLabel: String {
        String(format: "%02d/%02d", month, day)
    }

    public var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public func startOfDay(calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    public static func < (lhs: RecordingCalendarDay, rhs: RecordingCalendarDay) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }
}

public struct RecordingCalendarMonth: Hashable, Comparable, Sendable, Identifiable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    public init(date: Date, calendar: Calendar = .current) {
        let components = calendar.dateComponents([.year, .month], from: date)
        self.year = components.year ?? 1970
        self.month = components.month ?? 1
    }

    public var id: String {
        String(format: "%04d-%02d", year, month)
    }

    public var displayTitle: String {
        "\(year)年\(month)月"
    }

    public func addingMonths(_ value: Int, calendar: Calendar = .current) -> RecordingCalendarMonth {
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let shifted = calendar.date(byAdding: .month, value: value, to: start) else {
            return self
        }
        return RecordingCalendarMonth(date: shifted, calendar: calendar)
    }

    public func numberOfDays(calendar: Calendar = .current) -> Int {
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = calendar.range(of: .day, in: .month, for: start) else {
            return 30
        }
        return range.count
    }

    /// Sunday = 0 ... Saturday = 6.
    public func firstWeekdayOffset(calendar: Calendar = .current) -> Int {
        guard let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else {
            return 0
        }
        let weekday = calendar.component(.weekday, from: start)
        return (weekday - 1 + 7) % 7
    }

    public static func < (lhs: RecordingCalendarMonth, rhs: RecordingCalendarMonth) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        return lhs.month < rhs.month
    }
}

public struct AvailableRecordingMonth: Hashable, Sendable, Identifiable {
    public let month: RecordingCalendarMonth
    public let count: Int

    public init(month: RecordingCalendarMonth, count: Int) {
        self.month = month
        self.count = count
    }

    public var id: String { month.id }
}

public enum RecordingTimeFilter: Equatable, Sendable {
    case all
    case today
    case last7Days
    case last30Days
    case thisYear
    case month(RecordingCalendarMonth)
    case day(RecordingCalendarDay)
    case dateRange(start: RecordingCalendarDay, end: RecordingCalendarDay)

    public var isActive: Bool {
        if case .all = self { return false }
        return true
    }

    public func buttonLabel(now: Date = Date(), calendar: Calendar = .current) -> String {
        switch self {
        case .all:
            return "全部时间"
        case .today:
            return "今天"
        case .last7Days:
            return "最近 7 天"
        case .last30Days:
            return "最近 30 天"
        case .thisYear:
            return "今年 (\(calendar.component(.year, from: now)))"
        case let .month(month):
            return month.displayTitle
        case let .day(day):
            let currentYear = calendar.component(.year, from: now)
            return day.year == currentYear ? day.shortLabel : day.isoString
        case let .dateRange(start, end):
            let lower = min(start, end)
            let upper = max(start, end)
            if lower == upper {
                return RecordingTimeFilter.day(lower).buttonLabel(now: now, calendar: calendar)
            }
            return "\(lower.compactNumericLabel) ~ \(upper.compactNumericLabel)"
        }
    }

    public func matches(_ recordedAt: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let dayDiff = RecordingTimeOrganization.calendarDayDifference(from: recordedAt, to: now, calendar: calendar)
        switch self {
        case .all:
            return true
        case .today:
            return dayDiff == 0
        case .last7Days:
            return (0 ... 6).contains(dayDiff)
        case .last30Days:
            return (0 ... 29).contains(dayDiff)
        case .thisYear:
            return calendar.component(.year, from: recordedAt) == calendar.component(.year, from: now)
        case let .month(month):
            return RecordingCalendarMonth(date: recordedAt, calendar: calendar) == month
        case let .day(day):
            return RecordingCalendarDay(date: recordedAt, calendar: calendar) == day
        case let .dateRange(start, end):
            let lower = min(start, end)
            let upper = max(start, end)
            let target = RecordingCalendarDay(date: recordedAt, calendar: calendar)
            return target >= lower && target <= upper
        }
    }
}

public enum RecordingTimeBucket: Hashable, Sendable {
    case today
    case yesterday
    case last7Days
    case month(RecordingCalendarMonth)

    public var id: String {
        switch self {
        case .today: return "bucket:today"
        case .yesterday: return "bucket:yesterday"
        case .last7Days: return "bucket:last7"
        case let .month(month): return "bucket:month:\(month.id)"
        }
    }

    public var title: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .last7Days: return "最近 7 天"
        case let .month(month): return month.displayTitle
        }
    }

    public var sortKey: Int {
        switch self {
        case .today: return 999_999
        case .yesterday: return 999_998
        case .last7Days: return 999_997
        case let .month(month): return month.year * 100 + month.month
        }
    }
}

public struct RecordingTimeSection: Identifiable, Sendable {
    public let bucket: RecordingTimeBucket
    public let records: [RecordingRecord]

    public init(bucket: RecordingTimeBucket, records: [RecordingRecord]) {
        self.bucket = bucket
        self.records = records
    }

    public var id: String { bucket.id }
    public var title: String { bucket.title }
}

public enum RecordingTimeOrganization {
    private static let weekdayShortNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
    private static let weekdayLongNames = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]

    public static func weekdayShortName(for date: Date, calendar: Calendar = .current) -> String {
        let index = max(0, min(6, calendar.component(.weekday, from: date) - 1))
        return weekdayShortNames[index]
    }

    public static func weekdayLongName(for date: Date, calendar: Calendar = .current) -> String {
        let index = max(0, min(6, calendar.component(.weekday, from: date) - 1))
        return weekdayLongNames[index]
    }

    /// Deterministic Scheme B card timestamp: `yyyy-MM-dd 周X HH:mm`.
    public static func formatCardDateWithWeekday(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let weekday = weekdayShortName(for: date, calendar: calendar)
        return String(format: "%04d-%02d-%02d %@ %02d:%02d", year, month, day, weekday, hour, minute)
    }

    public static func calendarDayDifference(
        from recordedAt: Date,
        to now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let start = calendar.startOfDay(for: recordedAt)
        let end = calendar.startOfDay(for: now)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    public static func bucket(
        for recordedAt: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> RecordingTimeBucket {
        let diff = calendarDayDifference(from: recordedAt, to: now, calendar: calendar)
        switch diff {
        case 0:
            return .today
        case 1:
            return .yesterday
        case 2 ... 6:
            return .last7Days
        default:
            return .month(RecordingCalendarMonth(date: recordedAt, calendar: calendar))
        }
    }

    public static func group(
        _ records: [RecordingRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [RecordingTimeSection] {
        var grouped: [RecordingTimeBucket: [RecordingRecord]] = [:]
        grouped.reserveCapacity(8)
        for record in records {
            let bucket = bucket(for: record.recordedAt, now: now, calendar: calendar)
            grouped[bucket, default: []].append(record)
        }
        return grouped
            .map { bucket, items in
                let sortedItems = items.sorted { lhs, rhs in
                    if lhs.recordedAt != rhs.recordedAt {
                        return lhs.recordedAt > rhs.recordedAt
                    }
                    return lhs.id < rhs.id
                }
                return RecordingTimeSection(bucket: bucket, records: sortedItems)
            }
            .sorted { lhs, rhs in
                lhs.bucket.sortKey > rhs.bucket.sortKey
            }
    }

    public static func availableMonths(
        from records: [RecordingRecord],
        calendar: Calendar = .current
    ) -> [AvailableRecordingMonth] {
        var counts: [RecordingCalendarMonth: Int] = [:]
        for record in records {
            let month = RecordingCalendarMonth(date: record.recordedAt, calendar: calendar)
            counts[month, default: 0] += 1
        }
        return counts
            .map { AvailableRecordingMonth(month: $0.key, count: $0.value) }
            .sorted { $0.month > $1.month }
    }

    public static func recordingDays(
        from records: [RecordingRecord],
        calendar: Calendar = .current
    ) -> Set<RecordingCalendarDay> {
        Set(records.map { RecordingCalendarDay(date: $0.recordedAt, calendar: calendar) })
    }

    public static func matchesNaturalDateQuery(
        _ recordedAt: Date,
        query: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: recordedAt)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let paddedMonth = String(format: "%02d", month)
        let paddedDay = String(format: "%02d", day)
        let paddedHour = String(format: "%02d", hour)
        let paddedMinute = String(format: "%02d", minute)
        let weekdayShort = weekdayShortName(for: recordedAt, calendar: calendar)
        let weekdayLong = weekdayLongName(for: recordedAt, calendar: calendar)

        var exactTokens: Set<String> = [
            "\(year)年",
            "\(year)年\(month)月",
            "\(year)年\(paddedMonth)月",
            "\(year)年\(month)月\(day)日",
            "\(year)年\(paddedMonth)月\(paddedDay)日",
            "\(year)年\(month)月\(day)号",
            "\(year)年\(paddedMonth)月\(paddedDay)号",
            "\(month)月",
            "\(paddedMonth)月",
            "\(month)月\(day)日",
            "\(paddedMonth)月\(paddedDay)日",
            "\(month)月\(day)号",
            "\(paddedMonth)月\(paddedDay)号",
            weekdayShort,
            weekdayLong,
        ]
        if components.weekday == 1 {
            exactTokens.insert("星期天")
        }

        let diff = calendarDayDifference(from: recordedAt, to: now, calendar: calendar)
        if diff == 0 {
            exactTokens.insert("今天")
        } else if diff == 1 {
            exactTokens.insert("昨天")
        }
        if (0 ... 6).contains(diff) {
            exactTokens.insert("本周")
            exactTokens.insert("最近7天")
            exactTokens.insert("最近 7 天")
        }
        let nowYear = calendar.component(.year, from: now)
        let nowMonth = calendar.component(.month, from: now)
        if year == nowYear {
            exactTokens.insert("今年")
            if month == nowMonth {
                exactTokens.insert("本月")
            }
        }

        if exactTokens.contains(trimmed) {
            return true
        }

        let lowerQuery = trimmed.lowercased()
        let numericFormats = [
            String(format: "%04d-%02d-%02d %@:%@", year, month, day, paddedHour, paddedMinute),
            String(format: "%04d/%02d/%02d", year, month, day),
            String(format: "%04d.%02d.%02d", year, month, day),
            String(format: "%04d%02d%02d", year, month, day),
            "\(year)-\(month)-\(day)",
            "\(year)/\(month)/\(day)",
        ]
        return numericFormats.contains { $0.lowercased().contains(lowerQuery) }
    }
}
