import Foundation

enum DateFormatting: Sendable {
    nonisolated(unsafe) private static let rfc3339Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    nonisolated(unsafe) private static let rfc3339FallbackFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let dateOnlyFormatter: DateFormatter = {
        let f = DateFormatter()
        // Fixed-format output must not follow the user's locale, calendar, or
        // numbering system (Apple QA1480); pin them so the wire format stays RFC 3339.
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd'T'00:00:00.000'Z'"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static let displayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func parseRFC3339(_ string: String) -> Date? {
        rfc3339Formatter.date(from: string)
            ?? rfc3339FallbackFormatter.date(from: string)
    }

    static func formatRFC3339(_ date: Date) -> String {
        dateOnlyFormatter.string(from: date)
    }

    /// Full RFC 3339 timestamp with fractional seconds, the shape Google uses
    /// for `updated` (e.g. `2026-03-14T09:30:00.000Z`).
    static func formatRFC3339Timestamp(_ date: Date) -> String {
        rfc3339Formatter.string(from: date)
    }

    // The wire format's year/month/day are Gregorian, so extraction and
    // reconstruction both use a fixed Gregorian calendar; `calendar` supplies
    // only the user's time zone and day boundaries. Interpreting the raw
    // numbers in a non-Gregorian user calendar (Buddhist, Japanese) would
    // shift dates by entire eras in both directions.
    static func parseGoogleTaskDueDate(_ string: String, calendar: Calendar = .current) -> Date? {
        guard let date = parseRFC3339(string) else { return nil }

        let components = googleTaskDueDateComponents(from: date)
        guard
            let year = components.year,
            let month = components.month,
            let day = components.day
        else {
            return nil
        }

        return startOfGregorianDay(year: year, month: month, day: day, calendar: calendar)
    }

    /// The start of a Gregorian day in the user's time zone.
    static func startOfGregorianDay(year: Int, month: Int, day: Int, calendar: Calendar = .current) -> Date? {
        gregorianCalendar(in: calendar.timeZone)
            .date(from: DateComponents(year: year, month: month, day: day))
            .map { calendar.startOfDay(for: $0) }
    }

    /// The Gregorian year, month and day `date` falls on in the user's time zone.
    static func gregorianDay(of date: Date, calendar: Calendar = .current) -> DateComponents {
        gregorianCalendar(in: calendar.timeZone)
            .dateComponents([.year, .month, .day], from: date)
    }

    static func formatGoogleTaskDueDate(_ date: Date, calendar: Calendar = .current) -> String {
        let components = gregorianDay(of: date, calendar: calendar)
        guard
            let year = components.year,
            let month = components.month,
            let day = components.day
        else {
            return formatRFC3339(date)
        }

        return String(format: "%04d-%02d-%02dT00:00:00.000Z", year, month, day)
    }

    static func displayString(_ date: Date) -> String {
        displayFormatter.string(from: date)
    }

    static func relativeString(from date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today"
        } else if isDate(date, offsetBy: 1, from: now, calendar: calendar) {
            return "Tomorrow"
        } else if isDate(date, offsetBy: -1, from: now, calendar: calendar) {
            return "Yesterday"
        } else {
            return displayString(date)
        }
    }

    /// The same in as few letters as say it: "Dec 19", and the year only when
    /// it is another one.
    static func shortString(
        from date: Date, relativeTo now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        for (offset, name) in [(-1, "Yesterday"), (0, "Today"), (1, "Tomorrow")]
        where isDate(date, offsetBy: offset, from: now, calendar: calendar) {
            return name
        }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
    }

    private static func googleTaskDueDateComponents(from date: Date) -> DateComponents {
        gregorianCalendar(in: TimeZone(secondsFromGMT: 0)!)
            .dateComponents([.year, .month, .day], from: date)
    }

    private static func gregorianCalendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func isDate(_ date: Date, offsetBy dayOffset: Int, from now: Date, calendar: Calendar) -> Bool {
        guard let comparisonDate = calendar.date(
            byAdding: .day,
            value: dayOffset,
            to: calendar.startOfDay(for: now)
        ) else {
            return false
        }

        return calendar.isDate(date, inSameDayAs: comparisonDate)
    }
}
