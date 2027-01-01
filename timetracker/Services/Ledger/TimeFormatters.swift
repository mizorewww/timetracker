import Foundation

enum DurationFormatter {
    /// Hours and minutes, and seconds only below one minute.
    nonisolated static func compact(
        _ seconds: Int,
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let isShort = seconds < 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = isShort ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(isShort ? max(0, seconds) : seconds / 60 * 60).formatted(
            .units(
                allowed: units,
                width: .abbreviated,
                maximumUnitCount: 2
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
            return compact(safeSeconds, locale: locale)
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
            formatter.formattingContext = .beginningOfSentence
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

    /// `namesHalf` is false for a clock of 12 hours without "AM" and "PM".
    nonisolated static func hourMinute(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent,
        namesHalf: Bool = true
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: .autoupdatingCurrent,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
            .hour(.defaultDigits(amPM: namesHalf ? .abbreviated : .omitted))
            .minute()
        )
    }

    nonisolated static func monthDayHourMinute(
        _ date: Date,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        date.formatted(
            Date.FormatStyle(
                locale: .autoupdatingCurrent,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
            .month(.abbreviated)
            .day()
            .hour()
            .minute()
        )
    }

    static func stoppedAgo(
        _ date: Date,
        isFinishedFocus: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        let elapsed = now.timeIntervalSince(date)
        guard elapsed >= 60 else {
            return isFinishedFocus ? TimersText.focusFinished : AppStrings.localized("timerBar.stoppedJustNow")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        let relative = formatter.localizedString(for: date, relativeTo: now)
        return String(format: AppStrings.localized(isFinishedFocus ? "timerBar.focusFinishedAgoFormat" : "timerBar.stoppedAgoFormat"), relative)
    }
}
