import Foundation

/// The rows an editor was opened with. A save is refused when one of them has
/// changed since.
nonisolated struct TaskEditorDraftBaseline: Equatable, Sendable {
    let taskMutationID: UUID
    let checklistItemMutationIDs: [UUID: UUID]
    let checklistVisualMutationIDs: [UUID: UUID]
    let categoryAssignmentMutationID: UUID?
    let quantityGoalMutationID: UUID?
    let recurrenceRuleMutationID: UUID?
    var quantityEntryRevision: UUID

    @MainActor
    init(
        task: TaskNode,
        categoryAssignment: TaskCategoryAssignment?,
        checklistItems: [ChecklistItem],
        visualByChecklistID: [UUID: ChecklistItemVisual],
        quantityGoal: TaskQuantityGoal?,
        recurrenceRule: TaskRecurrenceRule?,
        quantityEntries: [TaskQuantityEntry]
    ) {
        taskMutationID = task.clientMutationID
        checklistItemMutationIDs = checklistItems.reduce(into: [:]) { $0[$1.id] = $1.clientMutationID }
        checklistVisualMutationIDs = checklistItems.reduce(into: [:]) {
            $0[$1.id] = visualByChecklistID[$1.id]?.clientMutationID
        }
        categoryAssignmentMutationID = categoryAssignment?.clientMutationID
        quantityGoalMutationID = quantityGoal?.clientMutationID
        recurrenceRuleMutationID = recurrenceRule?.clientMutationID
        quantityEntryRevision = TaskQuantityEntryRevision.value(taskID: task.id, entries: quantityEntries)
    }
}

nonisolated struct TaskEditorDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    var baseline: TaskEditorDraftBaseline?
    var taskID: UUID?
    var title: String
    var parentID: UUID?
    var categoryID: UUID?
    var colorHex: String
    var iconName: String
    var notes: String
    var estimatedMinutes: Int?
    var hasDueDate: Bool
    var dueAt: Date
    var checklistItems: [ChecklistEditorDraft]
    var quantityGoal: TaskQuantityGoalDraft?
    var confirmsQuantityProgressReset = false
    var dailyRecurrence: TaskDailyRecurrenceDraft?

    init(parentID: UUID?, categoryID: UUID? = nil) {
        id = UUID()
        baseline = nil
        taskID = nil
        title = ""
        self.parentID = parentID
        self.categoryID = parentID == nil ? categoryID : nil
        colorHex = "1677FF"
        iconName = "checkmark.circle"
        notes = ""
        estimatedMinutes = nil
        hasDueDate = false
        dueAt = Date()
        checklistItems = []
        quantityGoal = nil
        confirmsQuantityProgressReset = false
        dailyRecurrence = nil
    }

    @MainActor
    init(
        task: TaskNode,
        categoryID: UUID? = nil,
        categoryAssignment: TaskCategoryAssignment? = nil,
        checklistItems: [ChecklistItem],
        visualByChecklistID: [UUID: ChecklistItemVisual] = [:],
        quantityGoal: TaskQuantityGoal? = nil,
        recurrenceRule: TaskRecurrenceRule? = nil,
        quantityEntries: [TaskQuantityEntry] = []
    ) {
        id = UUID()
        baseline = TaskEditorDraftBaseline(
            task: task,
            categoryAssignment: categoryAssignment,
            checklistItems: checklistItems,
            visualByChecklistID: visualByChecklistID,
            quantityGoal: quantityGoal,
            recurrenceRule: recurrenceRule,
            quantityEntries: quantityEntries
        )
        taskID = task.id
        title = task.title
        parentID = task.parentID
        self.categoryID = task.parentID == nil ? categoryID : nil
        colorHex = task.colorHex ?? "1677FF"
        iconName = task.iconName ?? "checkmark.circle"
        notes = task.notes ?? ""
        estimatedMinutes = TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds).map { $0 / 60 }
        hasDueDate = task.dueAt != nil
        dueAt = task.dueAt ?? Date()
        self.checklistItems = checklistItems.map { item in
            ChecklistEditorDraft(item: item, visual: visualByChecklistID[item.id])
        }
        self.quantityGoal = quantityGoal.map(TaskQuantityGoalDraft.init)
        confirmsQuantityProgressReset = false
        dailyRecurrence = recurrenceRule.map(
            TaskDailyRecurrenceDraft.init
        )
    }
}

struct ManualTimeDraft: Identifiable, Equatable {
    let id = UUID()
    var taskID: UUID?
    var startedAt: Date
    var endedAt: Date
    var note: String

    init(taskID: UUID?) {
        let end = Date()
        self.taskID = taskID
        startedAt = end.addingTimeInterval(-30 * 60)
        endedAt = end
        note = ""
    }
}

nonisolated struct SegmentEditorDraftBaseline: Hashable, Sendable {
    let segmentID: UUID
    let sessionID: UUID
    let taskID: UUID
    let startedAt: Date
    let endedAt: Date?
    let sourceRaw: String
    let updatedAt: Date
    let deviceID: String
    let deletedAt: Date?
    let sessionMutationID: UUID?
    let pomodoroPhase: PomodoroPhaseToken?

    @MainActor
    init(
        segment: TimeSegment,
        sessionMutationID: UUID? = nil,
        pomodoroPhase: PomodoroPhaseToken? = nil
    ) {
        segmentID = segment.id
        sessionID = segment.sessionID
        taskID = segment.taskID
        startedAt = segment.startedAt
        endedAt = segment.endedAt
        sourceRaw = segment.sourceRaw
        updatedAt = segment.updatedAt
        deviceID = segment.deviceID
        deletedAt = segment.deletedAt
        self.sessionMutationID = sessionMutationID
        self.pomodoroPhase = pomodoroPhase
    }
}

struct SegmentEditorDraft: Identifiable, Equatable {
    let id = UUID()
    let segmentID: UUID
    var taskID: UUID?
    var startedAt: Date
    var endedAt: Date
    let wasActive: Bool
    var isActive: Bool
    var note: String
    var source: TimeSessionSource
    let baseline: SegmentEditorDraftBaseline

    init(
        segment: TimeSegment,
        note: String,
        sessionMutationID: UUID? = nil,
        pomodoroPhase: PomodoroPhaseToken? = nil
    ) {
        segmentID = segment.id
        taskID = segment.taskID
        startedAt = segment.startedAt
        endedAt = segment.endedAt ?? Date()
        let isActive = segment.endedAt == nil
        wasActive = isActive
        self.isActive = isActive
        self.note = note
        source = segment.source
        baseline = SegmentEditorDraftBaseline(
            segment: segment,
            sessionMutationID: sessionMutationID,
            pomodoroPhase: pomodoroPhase
        )
    }
}
