import ClerkCore
import Foundation
import Testing

@Suite("RecordingTimeOrganizationTests")
struct RecordingTimeOrganizationTests {
    private static func makeCalendar(localeIdentifier: String = "zh_CN") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.locale = Locale(identifier: localeIdentifier)
        return calendar
    }

    private static func makeDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        _ hour: Int = 10,
        _ minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func makeRecord(id: String, recordedAt: Date) -> RecordingRecord {
        RecordingRecord(
            id: id,
            sourceID: "src-\(id)",
            sourcePath: "/tmp/\(id).m4a",
            contentHash: "hash-\(id)",
            title: "录音 \(id)",
            recordedAt: recordedAt,
            durationSeconds: 120,
            status: .done
        )
    }

    @Test("Mutually exclusive bucketing, ordering, boundaries, and empty-section omission")
    func bucketingAndGrouping() {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(2026, 12, 29, 19, 30, calendar: calendar)

        let records = [
            Self.makeRecord(id: "cross-year", recordedAt: Self.makeDate(2025, 12, 19, 17, 30, calendar: calendar)),
            Self.makeRecord(id: "nov", recordedAt: Self.makeDate(2026, 11, 24, 14, 0, calendar: calendar)),
            Self.makeRecord(id: "day-7", recordedAt: Self.makeDate(2026, 12, 22, 9, 0, calendar: calendar)),
            Self.makeRecord(id: "day-6", recordedAt: Self.makeDate(2026, 12, 23, 15, 0, calendar: calendar)),
            Self.makeRecord(id: "day-2", recordedAt: Self.makeDate(2026, 12, 27, 10, 20, calendar: calendar)),
            Self.makeRecord(id: "today-early", recordedAt: Self.makeDate(2026, 12, 29, 8, 15, calendar: calendar)),
            Self.makeRecord(id: "today-late", recordedAt: Self.makeDate(2026, 12, 29, 14, 30, calendar: calendar)),
        ]

        let sections = RecordingTimeOrganization.group(records, now: now, calendar: calendar)

        // Yesterday is intentionally absent and must be omitted
        #expect(sections.map(\.title) == ["今天", "最近 7 天", "2026年12月", "2026年11月", "2025年12月"])
        #expect(sections[0].records.map(\.id) == ["today-late", "today-early"])
        #expect(sections[1].records.map(\.id) == ["day-2", "day-6"])
        #expect(sections[2].records.map(\.id) == ["day-7"])
        #expect(sections[3].records.map(\.id) == ["nov"])
        #expect(sections[4].records.map(\.id) == ["cross-year"])

        // Cross-year recent-7-days boundary check
        let jan2Now = Self.makeDate(2027, 1, 2, 12, 0, calendar: calendar)
        let dec29 = Self.makeDate(2026, 12, 29, 10, 0, calendar: calendar)
        #expect(RecordingTimeOrganization.bucket(for: dec29, now: jan2Now, calendar: calendar) == .last7Days)
    }

    @Test("Available months counts and recording days set")
    func availableMonthsAndDays() {
        let calendar = Self.makeCalendar()
        let records = [
            Self.makeRecord(id: "a", recordedAt: Self.makeDate(2026, 12, 29, 9, 0, calendar: calendar)),
            Self.makeRecord(id: "b", recordedAt: Self.makeDate(2026, 12, 29, 18, 0, calendar: calendar)),
            Self.makeRecord(id: "c", recordedAt: Self.makeDate(2026, 12, 12, 11, 5, calendar: calendar)),
            Self.makeRecord(id: "d", recordedAt: Self.makeDate(2026, 11, 8, 9, 45, calendar: calendar)),
        ]

        let months = RecordingTimeOrganization.availableMonths(from: records, calendar: calendar)
        #expect(months == [
            AvailableRecordingMonth(month: RecordingCalendarMonth(year: 2026, month: 12), count: 3),
            AvailableRecordingMonth(month: RecordingCalendarMonth(year: 2026, month: 11), count: 1),
        ])

        let days = RecordingTimeOrganization.recordingDays(from: records, calendar: calendar)
        #expect(days.count == 3)
        #expect(days.contains(RecordingCalendarDay(year: 2026, month: 12, day: 29)))
        #expect(days.contains(RecordingCalendarDay(year: 2026, month: 12, day: 12)))
        #expect(days.contains(RecordingCalendarDay(year: 2026, month: 11, day: 8)))
    }

    @Test("RecordingTimeFilter matches presets, months, days, and reversed ranges")
    func timeFilterMatching() {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(2026, 12, 29, 19, 30, calendar: calendar)
        let today = Self.makeDate(2026, 12, 29, 8, 0, calendar: calendar)
        let sixDaysAgo = Self.makeDate(2026, 12, 23, 8, 0, calendar: calendar)
        let sevenDaysAgo = Self.makeDate(2026, 12, 22, 8, 0, calendar: calendar)
        let twentyNineDaysAgo = Self.makeDate(2026, 11, 30, 8, 0, calendar: calendar)
        let thirtyDaysAgo = Self.makeDate(2026, 11, 29, 8, 0, calendar: calendar)
        let lastYear = Self.makeDate(2025, 12, 29, 8, 0, calendar: calendar)

        #expect(RecordingTimeFilter.all.matches(lastYear, now: now, calendar: calendar))
        #expect(RecordingTimeFilter.today.matches(today, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.today.matches(sixDaysAgo, now: now, calendar: calendar))

        #expect(RecordingTimeFilter.last7Days.matches(sixDaysAgo, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.last7Days.matches(sevenDaysAgo, now: now, calendar: calendar))

        #expect(RecordingTimeFilter.last30Days.matches(twentyNineDaysAgo, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.last30Days.matches(thirtyDaysAgo, now: now, calendar: calendar))

        #expect(RecordingTimeFilter.thisYear.matches(thirtyDaysAgo, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.thisYear.matches(lastYear, now: now, calendar: calendar))

        let nov2026 = RecordingCalendarMonth(year: 2026, month: 11)
        #expect(RecordingTimeFilter.month(nov2026).matches(twentyNineDaysAgo, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.month(nov2026).matches(today, now: now, calendar: calendar))

        let day23 = RecordingCalendarDay(year: 2026, month: 12, day: 23)
        #expect(RecordingTimeFilter.day(day23).matches(sixDaysAgo, now: now, calendar: calendar))
        #expect(!RecordingTimeFilter.day(day23).matches(sevenDaysAgo, now: now, calendar: calendar))

        let reversed = RecordingTimeFilter.dateRange(
            start: RecordingCalendarDay(year: 2026, month: 12, day: 29),
            end: RecordingCalendarDay(year: 2026, month: 12, day: 22)
        )
        #expect(reversed.matches(today, now: now, calendar: calendar))
        #expect(reversed.matches(sixDaysAgo, now: now, calendar: calendar))
        #expect(reversed.matches(sevenDaysAgo, now: now, calendar: calendar))
        #expect(!reversed.matches(twentyNineDaysAgo, now: now, calendar: calendar))
    }

    @Test("Natural Chinese date query matching avoids substring false positives")
    func naturalDateQueryMatching() {
        let calendar = Self.makeCalendar()
        let now = Self.makeDate(2026, 12, 29, 19, 30, calendar: calendar)
        let nov24 = Self.makeDate(2026, 11, 24, 14, 0, calendar: calendar)
        let dec26 = Self.makeDate(2026, 12, 26, 10, 20, calendar: calendar)
        let dec28 = Self.makeDate(2026, 12, 28, 16, 10, calendar: calendar)
        let dec29 = Self.makeDate(2026, 12, 29, 14, 30, calendar: calendar)

        // Exact natural Chinese tokens
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec29, query: "今天", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "昨天", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec26, query: "周六", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec26, query: "星期六", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(nov24, query: "11月", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(nov24, query: "2026年11月", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "12月28日", now: now, calendar: calendar))

        // Negative check: "1月" must NOT match November or December
        #expect(!RecordingTimeOrganization.matchesNaturalDateQuery(nov24, query: "1月", now: now, calendar: calendar))
        #expect(!RecordingTimeOrganization.matchesNaturalDateQuery(dec26, query: "1月", now: now, calendar: calendar))
        #expect(!RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "2月", now: now, calendar: calendar))

        // ISO, slash, dot, compact numeric formats
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "2026-12-28", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "2026/12/28", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "2026.12.28", now: now, calendar: calendar))
        #expect(RecordingTimeOrganization.matchesNaturalDateQuery(dec28, query: "20261228", now: now, calendar: calendar))
    }

    @Test("Card date format is deterministic Chinese weekday regardless of locale")
    func deterministicChineseWeekdayFormat() {
        let englishCalendar = Self.makeCalendar(localeIdentifier: "en_US_POSIX")
        let dec26 = Self.makeDate(2026, 12, 26, 10, 20, calendar: englishCalendar)
        #expect(RecordingTimeOrganization.formatCardDateWithWeekday(dec26, calendar: englishCalendar) == "2026-12-26 周六 10:20")
    }
}
