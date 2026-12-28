import Foundation
import SwiftData

nonisolated enum TaskRecurrenceCadence: String, CaseIterable, Codable {
    case daily
    case weekly
    case monthly
}

nonisolated enum TaskRecurrenceDayKey {
    static func value(
        for date: Date,
        timeZone: TimeZone
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        let components = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        return String(
            format: "%04d-%02d-%02d",
            locale: Locale(identifier: "en_US_POSIX"),
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    static func isCanonical(_ value: String) -> Bool {
        date(from: value, timeZone: .gmt) != nil
    }

    static func date(
        from value: String,
        timeZoneIdentifier: String
    ) -> Date? {
        guard let timeZone = TimeZone(identifier: timeZoneIdentifier) else {
            return nil
        }
        return date(from: value, timeZone: timeZone)
    }

    static func date(
        from value: String,
        timeZone: TimeZone
    ) -> Date? {
        let parts = value.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2])
        else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = timeZone
        let components = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day
        )
        guard let date = calendar.date(from: components),
              self.value(for: date, timeZone: timeZone) == value
        else {
            return nil
        }
        return date
    }

    static func generatedTaskSortOrder(for value: String) -> Double {
        guard let numeric = Double(
            value.replacingOccurrences(of: "-", with: "")
        ) else {
            return 0
        }
        return -numeric
    }
}

@Model
final class TaskRecurrenceRule {
    var id: UUID = UUID()
    var templateTaskID: UUID = UUID()
    var cadenceRaw: String = TaskRecurrenceCadence.daily.rawValue
    /// Every `interval` days, weeks or months.
    var interval: Int = 1
    /// The weekdays of a weekly rule, one bit each from Sunday. Zero means the
    /// weekday of `startDayKey`.
    var weekdayMask: Int = 0
    var startDayKey: String = ""
    var timeZoneIdentifier: String = "UTC"
    var isEnabled: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(
        templateTaskID: UUID,
        startDayKey: String,
        timeZoneIdentifier: String,
        cadence: TaskRecurrenceCadence = .daily,
        interval: Int = 1,
        weekdayMask: Int = 0,
        deviceID: String
    ) {
        id = TaskProgressIdentity.recurrenceRuleID(
            templateTaskID: templateTaskID
        )
        self.templateTaskID = templateTaskID
        cadenceRaw = cadence.rawValue
        self.interval = interval
        self.weekdayMask = weekdayMask
        self.startDayKey = startDayKey
        self.timeZoneIdentifier = timeZoneIdentifier
        isEnabled = true
        self.deviceID = deviceID
    }
}

@Model
final class TaskRecurrenceOccurrence {
    var id: UUID = UUID()
    var ruleID: UUID = UUID()
    var templateTaskID: UUID = UUID()
    var occurrenceDayKey: String = ""
    var timeZoneIdentifier: String = "UTC"
    var generatedTaskID: UUID = UUID()
    /// Skipped is not completed.
    var skippedAt: Date?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(
        ruleID: UUID,
        templateTaskID: UUID,
        occurrenceDayKey: String,
        timeZoneIdentifier: String,
        deviceID: String
    ) {
        id = TaskProgressIdentity.recurrenceOccurrenceID(
            ruleID: ruleID,
            dayKey: occurrenceDayKey
        )
        self.ruleID = ruleID
        self.templateTaskID = templateTaskID
        self.occurrenceDayKey = occurrenceDayKey
        self.timeZoneIdentifier = timeZoneIdentifier
        generatedTaskID = TaskProgressIdentity.generatedTaskID(
            ruleID: ruleID,
            dayKey: occurrenceDayKey
        )
        self.deviceID = deviceID
    }
}
