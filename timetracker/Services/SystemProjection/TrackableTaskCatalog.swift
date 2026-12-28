import Foundation
import SwiftData

/// The tasks a system surface may offer for tracking, with their tree paths.
/// Shared by the Widget/Watch materializer and the App Intents task query so
/// both apply the same availability rules.
nonisolated struct TrackableTaskCatalog {
    /// Deduplicated task rows, including tombstones, for ownership checks.
    let canonicalTaskRows: [TaskNode]
    let visibleTaskIDs: Set<UUID>
    let recurrence: TaskRecurrenceFacts
    let tree: TaskTreeIndexes
    /// Visible, directly trackable tasks in the order of the tree.
    let trackableTasks: [TaskNode]
    /// Earlier occurrences of repeating tasks, which are trackable but not offered.
    let latestRecurrenceTaskIDByEarlierID: [UUID: UUID]

    init(context: ModelContext) throws {
        canonicalTaskRows = try context
            .fetch(FetchDescriptor<TaskNode>())
            .deduplicatedByID()
        let tasks = canonicalTaskRows.filter { $0.deletedAt == nil }
        let deletedTaskIDs = Set(canonicalTaskRows.filter { $0.deletedAt != nil }.map(\.id))
        visibleTaskIDs = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)
        recurrence = try TaskRecurrenceFacts(
            taskIDs: Set(tasks.map(\.id)),
            deletedTaskIDs: deletedTaskIDs,
            rules: context
                .fetch(FetchDescriptor<TaskRecurrenceRule>())
                .visibleDeduplicatedByID(),
            occurrences: context
                .fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
                .visibleDeduplicatedByID()
        )
        let trackableTaskIDs = TaskTrackingAvailabilityService
            .directWorkTaskIDs(
                tasks: tasks,
                recurrenceRules: recurrence.rules,
                recurrenceOccurrences: recurrence.occurrences
            )
            .subtracting(recurrence.incompleteTemplateTaskIDs)
            .subtracting(recurrence.incompleteGeneratedTaskIDs)
        tree = TaskTreeService.indexes(tasks: tasks)
        trackableTasks = tree.tasksInTreeOrder.filter { trackableTaskIDs.contains($0.id) }
        latestRecurrenceTaskIDByEarlierID = TaskTrackingAvailabilityService
            .latestRecurrenceTaskIDByEarlierID(recurrence.occurrences)
    }

    /// Segments whose task row and owning session have arrived, in
    /// ledger order. A staged CloudKit import can deliver a segment first.
    func readableSegments(
        _ segments: [TimeSegment],
        sessions: [TimeSession]
    ) -> [TimeSegment] {
        let existingTaskIDs = Set(canonicalTaskRows.map(\.id))
        var taskIDBySessionID: [UUID: UUID] = [:]
        for session in sessions
            where existingTaskIDs.contains(session.taskID)
        {
            taskIDBySessionID[session.id] = session.taskID
        }
        return segments
            .filter {
                existingTaskIDs.contains($0.taskID) &&
                    taskIDBySessionID[$0.sessionID] == $0.taskID
            }
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.oldestFirst)
    }
}
