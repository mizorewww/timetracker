import Foundation

nonisolated struct TaskQuantityGoalDraft: Codable, Equatable, Sendable {
    var targetAmount: Int
    var unitLabel: String

    init(targetAmount: Int = 1, unitLabel: String = "") {
        self.targetAmount = targetAmount
        self.unitLabel = unitLabel
    }

    nonisolated init(goal: TaskQuantityGoal) {
        targetAmount = goal.targetAmount
        unitLabel = goal.unitLabel
    }
}

nonisolated struct TaskRecurrenceDraft: Codable, Equatable, Sendable {
    /// Monday through Friday (bits 1...5, where bit 0 is Sunday).
    static let weekdaysMask = 0b0111110
    static let validWeekdayMaskBits = 0b1111111

    var isEnabled: Bool
    var cadence: TaskRecurrenceCadence
    var interval: Int
    /// Weekly weekday bits from Sunday (`1 << 0`) through Saturday (`1 << 6`).
    /// Zero means the weekday of `startDayKey`.
    var weekdayMask: Int
    var startDayKey: String
    var timeZoneIdentifier: String

    init(
        isEnabled: Bool = true,
        cadence: TaskRecurrenceCadence = .daily,
        interval: Int = 1,
        weekdayMask: Int = 0,
        startDayKey: String,
        timeZoneIdentifier: String
    ) {
        self.isEnabled = isEnabled
        self.cadence = cadence
        self.interval = interval
        self.weekdayMask = weekdayMask
        self.startDayKey = startDayKey
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    init(
        cadence: TaskRecurrenceCadence = .daily,
        interval: Int = 1,
        weekdayMask: Int = 0,
        startingAt date: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) {
        isEnabled = true
        self.cadence = cadence
        self.interval = interval
        self.weekdayMask = weekdayMask
        startDayKey = TaskRecurrenceDayKey.value(
            for: date,
            timeZone: timeZone
        )
        timeZoneIdentifier = timeZone.identifier
    }

    nonisolated init(rule: TaskRecurrenceRule) {
        isEnabled = rule.isEnabled
        cadence = TaskRecurrenceCadence(rawValue: rule.cadenceRaw) ?? .daily
        interval = rule.interval
        weekdayMask = rule.weekdayMask
        startDayKey = rule.startDayKey
        timeZoneIdentifier = rule.timeZoneIdentifier
    }

    func normalized() -> Self {
        var copy = self
        copy.interval = max(1, interval)
        copy.weekdayMask = cadence == .weekly ? (weekdayMask & Self.validWeekdayMaskBits) : 0
        return copy
    }

    func summaryText(locale: Locale = .autoupdatingCurrent) -> String? {
        TaskRecurrenceSchedule(draft: self)?.summaryText(locale: locale)
    }
}
