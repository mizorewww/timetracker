import Foundation

enum DurationFormatter {
    nonisolated static func compact(
        _ seconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let safeSeconds = max(0, seconds)
        let wholeMinutes = safeSeconds / 60
        let duration = Duration.seconds(wholeMinutes * 60)
        return duration.formatted(
            .units(
                allowed: [.hours, .minutes],
                width: .abbreviated,
                maximumUnitCount: 2
            )
            .locale(locale)
        )
    }

    nonisolated static func chart(
        _ seconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let safeSeconds = max(0, seconds)
        guard safeSeconds < 60 else {
            return compact(safeSeconds, locale: locale)
        }
        return Duration.seconds(safeSeconds).formatted(
            .units(
                allowed: [.seconds],
                width: .abbreviated,
                maximumUnitCount: 1
            )
            .locale(locale)
        )
    }

    nonisolated static func chartAxis(
        _ seconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let safeSeconds = max(0, seconds)
        // The other marks name the unit.
        guard safeSeconds > 0 else { return 0.formatted(.number.locale(locale)) }
        guard safeSeconds % 60 != 0 else {
            return chart(safeSeconds, locale: locale)
        }
        return Duration.seconds(safeSeconds).formatted(
            .units(
                allowed: [.minutes, .seconds],
                width: .abbreviated,
                maximumUnitCount: 2
            )
            .locale(locale)
        )
    }

    nonisolated static func clock(_ seconds: Int) -> String {
        ElapsedClockFormatter.padded(seconds)
    }

    nonisolated static func spoken(
        _ seconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        Duration.seconds(max(0, seconds)).formatted(
            .units(
                allowed: [.hours, .minutes, .seconds],
                width: .wide,
                maximumUnitCount: 3
            )
            .locale(locale)
        )
    }
}

enum TimeDisplayFormatter {
    /// The days left until a date, such as "2 months, 3 days", or how long ago
    /// it was.
    static func countdown(to date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        guard day > today else {
            let formatter = RelativeDateTimeFormatter()
            formatter.dateTimeStyle = .named
            formatter.calendar = calendar
            return formatter.localizedString(from: calendar.dateComponents([.year, .month, .day], from: today, to: day))
        }
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.allowedUnits = [.year, .month, .day]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .full
        return formatter.string(from: today, to: day) ?? ""
    }

    nonisolated static func hourMinute(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
            .hour()
            .minute()
        )
    }

    nonisolated static func monthDayHourMinute(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
            .month(.abbreviated)
            .day()
            .hour()
            .minute()
        )
    }
}
