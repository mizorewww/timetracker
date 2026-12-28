import Foundation

nonisolated struct TaskQuantityProgressSnapshot: Equatable, Sendable {
    let taskID: UUID
    let goalMutationID: UUID
    let targetAmount: Int64
    let unitLabel: String
    let totalAmount: Int64
    let entryCount: Int
    let isRecordingAllowed: Bool

    var remainingAmount: Int64 {
        max(targetAmount - totalAmount, 0)
    }

    var fractionCompleted: Double {
        guard targetAmount > 0 else { return 0 }
        return min(max(Double(totalAmount) / Double(targetAmount), 0), 1)
    }
}

nonisolated enum TaskQuantityProgressReadState: Equatable, Sendable {
    case none
    case incomplete
    case available(TaskQuantityProgressSnapshot)
}

nonisolated struct TaskQuantityEntrySnapshot: Identifiable, Hashable, Sendable {
    let id: UUID
    let taskID: UUID
    let mutationID: UUID
    let amount: Int
    let recordedAt: Date

    @MainActor
    init(entry: TaskQuantityEntry) {
        id = entry.id
        taskID = entry.taskID
        mutationID = entry.clientMutationID
        amount = entry.amount
        recordedAt = entry.recordedAt
    }
}

nonisolated struct TaskRecurrenceOccurrenceSnapshot: Equatable, Sendable {
    let dayKey: String
    let timeZoneIdentifier: String
    let isSkipped: Bool

    @MainActor
    init(occurrence: TaskRecurrenceOccurrence) {
        dayKey = occurrence.occurrenceDayKey
        timeZoneIdentifier = occurrence.timeZoneIdentifier
        isSkipped = occurrence.skippedAt != nil
    }

    func formattedDateText(locale: Locale = .autoupdatingCurrent) -> String {
        guard let timeZone = TimeZone(identifier: timeZoneIdentifier),
              let date = TaskRecurrenceDayKey.date(from: dayKey, timeZone: timeZone)
        else {
            return dayKey
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return date.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
                .year().month(.abbreviated).day()
        )
    }
}

nonisolated enum TaskQuantityRecurrenceRole: Equatable, Sendable {
    case ordinary
    case template
    case generated(TaskRecurrenceOccurrenceSnapshot)
}

nonisolated struct TaskQuantityDetailSnapshot: Equatable, Sendable {
    let progress: TaskQuantityProgressSnapshot
    let entries: [TaskQuantityEntrySnapshot]
    let recurrenceRole: TaskQuantityRecurrenceRole
}

nonisolated enum TaskQuantityDetailReadModel: Equatable, Sendable {
    case none
    case incomplete
    case available(TaskQuantityDetailSnapshot)
}
