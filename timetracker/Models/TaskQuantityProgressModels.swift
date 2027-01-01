import Foundation

nonisolated struct TaskQuantityProgressSnapshot: Codable, Equatable, Sendable {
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

nonisolated struct TaskQuantityEntrySnapshot: Identifiable, Codable, Hashable, Sendable {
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

nonisolated extension TaskRecurrenceOccurrence {
    var dateText: String { Self.dateText(occurrenceDayKey) }

    static func dateText(_ dayKey: String) -> String {
        TaskRecurrenceDayKey.date(from: dayKey, timeZone: .autoupdatingCurrent).map { TaskAttributeFormatter.dateText(for: $0) } ?? dayKey
    }
}

nonisolated enum TaskQuantityRecurrenceRole: Equatable, Sendable {
    case ordinary
    case template
    case generated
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
