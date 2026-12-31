import Foundation

nonisolated struct TaskEditorDraft: Codable, Equatable, Sendable {
    /// Nil for a new task.
    let taskID: UUID?
    var title: String
    var parentID: UUID?
    var categoryID: UUID?
    /// Empty while none was chosen for a new task.
    var colorHex: String
    var iconName: String
    var notes: String
    var estimatedMinutes: Int?
    var startDayKey: String?
    var dueAt: Date?
    var remindAt: Date?
    var checklistItems: [ChecklistEditorDraft]
    var quantityGoal: TaskQuantityGoalDraft?
    var recurrence: TaskRecurrenceDraft?

    init(parentID: UUID?, categoryID: UUID? = nil) {
        taskID = nil
        title = ""
        self.parentID = parentID
        self.categoryID = parentID == nil ? categoryID : nil
        colorHex = ""
        iconName = TaskVisualPresentation.newTaskSymbolName
        notes = ""
        estimatedMinutes = nil
        startDayKey = nil
        dueAt = nil
        remindAt = nil
        checklistItems = []
        quantityGoal = nil
        recurrence = nil
    }

    @MainActor
    init(
        task: TaskNode,
        categoryID: UUID? = nil,
        checklistItems: [ChecklistItem],
        visualByChecklistID: [UUID: ChecklistItemVisual] = [:],
        quantityGoal: TaskQuantityGoal? = nil,
        recurrenceRule: TaskRecurrenceRule? = nil
    ) {
        taskID = task.id
        title = task.title
        parentID = task.parentID
        self.categoryID = task.parentID == nil ? categoryID : nil
        colorHex = task.colorHex ?? ChecklistVisualSanitizer.defaultColor
        iconName = task.iconName ?? TaskVisualPresentation.newTaskSymbolName
        notes = task.notes ?? ""
        estimatedMinutes = TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds).map { $0 / 60 }
        startDayKey = task.startDayKey
        dueAt = task.dueAt
        remindAt = task.remindAt
        self.checklistItems = checklistItems.map { item in
            ChecklistEditorDraft(item: item, visual: visualByChecklistID[item.id])
        }
        self.quantityGoal = quantityGoal.map(TaskQuantityGoalDraft.init)
        recurrence = recurrenceRule.map(TaskRecurrenceDraft.init)
    }
}

struct ManualTimeDraft: Identifiable, Equatable {
    let id = UUID()
    var taskID: UUID?
    var startedAt: Date
    var endedAt: Date
    var note: String

    init(taskID: UUID?, interval: DateInterval) {
        self.taskID = taskID
        startedAt = interval.start
        endedAt = interval.end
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
