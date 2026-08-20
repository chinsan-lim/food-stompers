import Foundation

public enum DayBucketing {
    /// Start-of-day boundary for `date` in the given (device-local)
    /// calendar's timezone. Two dates are "the same day" if they share
    /// this boundary — never a raw SQL `date()` cast, which would bucket
    /// by the database server's (UTC) timezone instead.
    public static func startOfDay(for date: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: date)
    }

    /// Groups items by local calendar day, keyed by each day's
    /// start-of-day Date.
    public static func groupByLocalDay<T>(
        items: [T],
        loggedAt: (T) -> Date,
        calendar: Calendar = .current
    ) -> [Date: [T]] {
        Dictionary(grouping: items) { startOfDay(for: loggedAt($0), calendar: calendar) }
    }

    /// Only the items whose `loggedAt` falls on the same local calendar
    /// day as `now`.
    public static func itemsForToday<T>(
        items: [T],
        loggedAt: (T) -> Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [T] {
        let today = startOfDay(for: now, calendar: calendar)
        return items.filter { startOfDay(for: loggedAt($0), calendar: calendar) == today }
    }
}
