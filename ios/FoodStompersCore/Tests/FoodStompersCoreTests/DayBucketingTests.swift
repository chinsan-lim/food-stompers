import XCTest
@testable import FoodStompersCore

final class DayBucketingTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return cal
    }

    func testItemsForTodayExcludesYesterdaysLateNightEntry() {
        let yesterday1159pm = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 23, minute: 59))!
        let today1201am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 1))!

        let result = DayBucketing.itemsForToday(
            items: [yesterday1159pm], loggedAt: { $0 }, now: today1201am, calendar: calendar
        )

        XCTAssertTrue(result.isEmpty, "an entry logged 11:59pm the prior day must not count as today")
    }

    func testItemsForTodayIncludesEntryLoggedMinutesAgoToday() {
        let today1201am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 1))!
        let today1205am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 5))!

        let result = DayBucketing.itemsForToday(
            items: [today1201am], loggedAt: { $0 }, now: today1205am, calendar: calendar
        )

        XCTAssertEqual(result, [today1201am])
    }

    func testGroupByLocalDaySeparatesTwoDifferentDays() {
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 12))!

        let groups = DayBucketing.groupByLocalDay(items: [day1, day2], loggedAt: { $0 }, calendar: calendar)

        XCTAssertEqual(groups.count, 2)
    }

    func testLocalDateKeyFormatsAsLiteralYyyyMmDd() {
        let date = calendar.date(from: DateComponents(year: 2026, month: 3, day: 5, hour: 14, minute: 30))!

        XCTAssertEqual(DayBucketing.localDateKey(for: date, calendar: calendar), "2026-03-05")
    }

    /// `localDayRange` is the inverse of `localDateKey`: a key produced by
    /// one, fed back into the other, must round-trip to the same key
    /// rather than drifting a day either way.
    func testLocalDayRangeRoundTripsWithLocalDateKey() {
        let date = calendar.date(from: DateComponents(year: 2026, month: 7, day: 19, hour: 23, minute: 45))!
        let key = DayBucketing.localDateKey(for: date, calendar: calendar)

        let range = DayBucketing.localDayRange(for: key, calendar: calendar)

        XCTAssertNotNil(range)
        // Any moment inside [start, end) must format back to the same key.
        XCTAssertEqual(DayBucketing.localDateKey(for: range!.start, calendar: calendar), key)
        let justBeforeEnd = range!.end.addingTimeInterval(-1)
        XCTAssertEqual(DayBucketing.localDateKey(for: justBeforeEnd, calendar: calendar), key)
        // The end boundary itself belongs to the next day.
        XCTAssertNotEqual(DayBucketing.localDateKey(for: range!.end, calendar: calendar), key)
    }

    /// `localDayRange`'s start must agree with `startOfDay`'s device-local-day
    /// semantics — the same boundary `itemsForToday`/`groupByLocalDay` use —
    /// so a day's `[start, end)` range and its "same local day" grouping
    /// never disagree about where midnight falls.
    func testLocalDayRangeStartMatchesStartOfDay() {
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 9))!
        let key = DayBucketing.localDateKey(for: date, calendar: calendar)

        let range = DayBucketing.localDayRange(for: key, calendar: calendar)

        XCTAssertEqual(range?.start, DayBucketing.startOfDay(for: date, calendar: calendar))
    }

    func testLocalDayRangeReturnsNilForMalformedKey() {
        XCTAssertNil(DayBucketing.localDayRange(for: "not-a-date", calendar: calendar))
    }
}
