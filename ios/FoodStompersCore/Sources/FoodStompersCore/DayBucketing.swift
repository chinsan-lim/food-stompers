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

    /// A literal-ASCII `yyyy-MM-dd` formatter bound to `calendar`'s time
    /// zone. Built fresh per call (rather than cached as a shared static)
    /// so this stays safe to call with different calendars — e.g. from
    /// tests pinning a specific time zone — without any shared mutable
    /// state. `en_US_POSIX` pins numbering, calendar, and separators so
    /// the output is always ASCII digits: under a locale whose default
    /// numbering system isn't Latin (e.g. `ar_SA` with `-u-nu-arab`), a
    /// bare `dateFormat` would render digits in that system and Postgres
    /// would reject the string — silently corrupting that user's day
    /// bucketing.
    private static func dateOnlyFormatter(calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        return formatter
    }

    /// Formats `date` into local device-calendar `yyyy-MM-dd`, matching the
    /// key used for `daily_steps.date`. The inverse of `localDayRange(for:)`.
    public static func localDateKey(for date: Date, calendar: Calendar = .current) -> String {
        dateOnlyFormatter(calendar: calendar).string(from: date)
    }

    /// The inverse of `localDateKey(for:)`: turns a `yyyy-MM-dd` day key
    /// back into the local-day `[start, end)` `Date` range it represents,
    /// for scoping a query to exactly that day.
    public static func localDayRange(for dateKey: String, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        guard let start = dateOnlyFormatter(calendar: calendar).date(from: dateKey) else { return nil }
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start, end)
    }
}
