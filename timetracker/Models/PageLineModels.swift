import Foundation
import SwiftData

nonisolated enum PageLineKind: String, CaseIterable, Codable, Sendable {
    case text
    case heading
    case task
}

/// One line of a page: of a day, or, with `projectID`, of a project. The tasks
/// of a project are its subtasks, which share its order with these lines.
@Model
final class PageLine {
    var id: UUID = UUID()
    var dayKey: String = ""
    var projectID: UUID?
    var kindRaw: String = PageLineKind.text.rawValue
    var text: String = ""
    var taskID: UUID?
    /// Places the line on the timeline of its day, for `minutes`.
    var startsAt: Date?
    var minutes: Int?
    var reason: String?
    var completedAt: Date?
    var sortOrder: Double = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date?
    var deviceID: String = ""
    var clientMutationID: UUID = UUID()

    init(
        id: UUID = UUID(),
        dayKey: String,
        kind: PageLineKind = .text,
        text: String = "",
        taskID: UUID? = nil,
        startsAt: Date? = nil,
        minutes: Int? = nil,
        reason: String? = nil,
        completedAt: Date? = nil,
        sortOrder: Double = 0,
        deviceID: String
    ) {
        self.id = id
        self.dayKey = dayKey
        kindRaw = kind.rawValue
        self.text = text
        self.taskID = taskID
        self.startsAt = startsAt
        self.minutes = minutes
        self.reason = reason
        self.completedAt = completedAt
        self.sortOrder = sortOrder
        createdAt = Date()
        updatedAt = Date()
        self.deviceID = deviceID
        clientMutationID = UUID()
    }
}

nonisolated extension PageLine {
    var kind: PageLineKind {
        get { PageLineKind(rawValue: kindRaw) ?? .text }
        set { kindRaw = newValue.rawValue }
    }

    var hasCustomStep: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// After a change of kind or text: only a task line names a task, and the
    /// tick of a step goes with it.
    func dropWhatNoLongerApplies() {
        if kind != .task { taskID = nil } else if hasCustomStep == false { completedAt = nil }
    }

    /// The task the timer and the tick of this line act on.
    func workTaskID(in recurrence: TaskRecurrenceFacts) -> UUID? {
        taskID.map { recurrence.workTaskID(for: $0, on: dayKey) }
    }

    /// Whether ticking marks only this line: it names a step, or a repeating
    /// task that has no task on this day.
    func keepsOwnCompletion(in recurrence: TaskRecurrenceFacts) -> Bool {
        hasCustomStep || workTaskID(in: recurrence).map(recurrence.isRepeating) ?? true
    }

    func setCompletedAt(_ next: Date?, now: Date, deviceID: String, recordingIn change: inout CompletionChange) {
        guard completedAt != next else { return }
        change.lines.updateValue(completedAt, forKey: id)
        completedAt = next
        markMutated(at: now, deviceID: deviceID)
    }

    func isCompleted(taskByID: [UUID: TaskNode], recurrence: TaskRecurrenceFacts) -> Bool {
        guard kind == .task else { return false }
        let taskCompleted = workTaskID(in: recurrence).flatMap { taskByID[$0]?.isCompleted }
        if keepsOwnCompletion(in: recurrence) {
            return completedAt != nil || taskCompleted == true
        }
        return taskCompleted ?? (completedAt != nil)
    }
}
