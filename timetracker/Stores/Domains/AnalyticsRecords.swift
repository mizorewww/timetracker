import Foundation

/// Value copies of the SwiftData rows analytics reads, taken on the main actor
/// so that the aggregation can run off it. The store's read models hold one row
/// per ID and none that was deleted.
nonisolated struct AnalyticsSegmentRecord: Sendable {
    let id: UUID
    let sessionID: UUID
    let taskID: UUID
    /// The daily task a day's task was made from, else the task itself.
    let dailyTaskID: UUID
    let startedAt: Date
    let endedAt: Date?
    let source: TimeSessionSource

    @MainActor
    init(_ segment: TimeSegment, dailyTaskID: UUID) {
        id = segment.id
        sessionID = segment.sessionID
        taskID = segment.taskID
        self.dailyTaskID = dailyTaskID
        startedAt = segment.startedAt
        endedAt = segment.endedAt
        source = segment.source
    }
}

nonisolated struct AnalyticsTaskRecord: Identifiable, Sendable {
    let id: UUID
    let parentID: UUID?
    let title: String
    let iconName: String?
    let colorHex: String?

    @MainActor
    init(_ task: TaskNode, parentID: UUID?) {
        id = task.id
        self.parentID = parentID
        title = task.title
        iconName = task.iconName
        colorHex = task.colorHex
    }
}

nonisolated struct AnalyticsCategoryRecord: Sendable {
    let id: UUID
    let title: String
    let iconName: String?
    let colorHex: String?

    @MainActor
    init(_ category: TaskCategory) {
        id = category.id
        title = category.title
        iconName = category.iconName
        colorHex = category.colorHex
    }
}

/// Everything one analytics period snapshot is computed from.
nonisolated struct AnalyticsSnapshotInput: Sendable {
    let range: AnalyticsRange
    let period: DateInterval
    let evaluatedAt: Date
    let calendar: Calendar
    let taskByID: [UUID: AnalyticsTaskRecord]
    /// Visible category of each root task, from the assignments' logical winners.
    let categoryByRootTaskID: [UUID: AnalyticsCategoryRecord]
    let segments: [AnalyticsSegmentRecord]
    /// What a task that is gone was called in its latest record.
    let recordedTitleByTaskID: [UUID: String]
    let cancelledPomodoroSessionIDs: Set<UUID>
    let taskPathByID: [UUID: String]
    let taskParentPathByID: [UUID: String]

    @MainActor
    init(
        range: AnalyticsRange,
        period: DateInterval,
        evaluatedAt: Date,
        calendar: Calendar,
        tasks: [AnalyticsTaskRecord],
        taskCategories: [TaskCategory],
        taskCategoryAssignments: [TaskCategoryAssignment],
        segments: [AnalyticsSegmentRecord],
        sessions: [TimeSession],
        cancelledPomodoroSessionIDs: Set<UUID>,
        taskPathByID: [UUID: String],
        taskParentPathByID: [UUID: String]
    ) {
        self.range = range
        self.period = period
        self.evaluatedAt = evaluatedAt
        self.calendar = calendar
        taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let categoryByID = Dictionary(uniqueKeysWithValues: taskCategories.map { ($0.id, AnalyticsCategoryRecord($0)) })
        categoryByRootTaskID = taskCategoryAssignments
            .logicalWinners(by: \.taskID)
            .compactMapValues { $0.deletedAt == nil ? categoryByID[$0.categoryID] : nil }
        self.segments = segments
        recordedTitleByTaskID = sessions
            .filter { $0.titleSnapshot?.isEmpty == false }
            .sorted { $0.startedAt < $1.startedAt }
            .reduce(into: [:]) { $0[$1.taskID] = $1.titleSnapshot }
        self.cancelledPomodoroSessionIDs = cancelledPomodoroSessionIDs
        self.taskPathByID = taskPathByID
        self.taskParentPathByID = taskParentPathByID
    }
}
