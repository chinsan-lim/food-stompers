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
}
