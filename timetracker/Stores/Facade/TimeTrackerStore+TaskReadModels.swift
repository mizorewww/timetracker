import Foundation

extension TimeTrackerStore {
    func isTaskAvailableForTracking(_ task: TaskNode) -> Bool {
        trackableTaskIDs.contains(task.id)
    }

    func canRecordTime(forTaskID taskID: UUID) -> Bool {
        taskID == TimeSession.unassignedTaskID || trackableTaskIDs.contains(taskID)
    }

    func isTaskVisible(_ task: TaskNode) -> Bool {
        visibleTaskIDs.contains(task.id)
    }

    func isTaskRecurrenceTemplate(_ task: TaskNode) -> Bool {
        _ = taskReadModelRevision
        return incompleteRecurrenceTemplateTaskIDs.contains(task.id) ||
            taskRecurrenceRules.contains { $0.templateTaskID == task.id }
    }

    func isGeneratedRecurrenceTask(taskID: UUID) -> Bool {
        _ = taskReadModelRevision
        return incompleteRecurrenceGeneratedTaskIDs.contains(taskID) ||
            taskRecurrenceOccurrences.contains { $0.generatedTaskID == taskID }
    }

    func taskHasActiveWork(taskID: UUID) -> Bool {
        activeSegment(for: taskID) != nil ||
            activePomodoroRun(for: taskID) != nil
    }

    /// Tasks that can be timed, in the order of the tree.
    var trackableTasks: [TaskNode] {
        // Read the tree first: only that is observed.
        let visibleTasks = visibleTasks
        if let cached = trackableTasksCache, cached.revision == taskReadModelRevision { return cached.tasks }
        let trackable = visibleTasks.filter(isTaskAvailableForTracking)
        trackableTasksCache = (taskReadModelRevision, trackable)
        return trackable
    }

    /// What the app suggests when nobody chose a task: every task that can be
    /// timed except the earlier days of a daily task.
    var suggestedTasks: [TaskNode] {
        trackableTasks.filter { latestDailyTaskIDByEarlierID[$0.id] == nil }
    }

    /// The task to offer for one remembered from before: a daily task moves on
    /// to its latest day.
    func latestTaskID(for taskID: UUID) -> UUID {
        latestDailyTaskIDByEarlierID[taskID] ?? taskID
    }

    /// The pinned tasks, including any this device has not received yet.
    var quickStartTaskIDs: [UUID] {
        AppPreferenceValueSanitizer.quickStartTaskIDs(preferences.quickStartTaskIDs.map(latestTaskID))
    }

    func rankedSuggestedTasks(
        excluding excludedIDs: Set<UUID> = [],
        pinnedTaskIDs: [UUID] = [],
        at now: Date = Date(),
        calendar: Calendar = .current,
        limit: Int
    ) -> [TaskNode] {
        _ = analyticsRevision
        _ = taskReadModelRevision
        _ = pageLinesRevision
        let candidates = suggestedTasks.map { RankingCandidateTask(id: $0.id, updatedAt: $0.updatedAt) }
        let windowStart = now.addingTimeInterval(-TaskUsageRankingService.historyWindowDays * 86400)
        let starts: [RankingStartEvent] = ledgerDomainStore.segmentSnapshotByID.values.compactMap { snapshot in
            guard snapshot.startedAt <= now,
                  snapshot.startedAt >= windowStart,
                  ledgerDomainStore.isReadable(snapshot)
            else {
                return nil
            }
            return RankingStartEvent(
                taskID: latestTaskID(for: snapshot.taskID),
                startedAt: snapshot.startedAt
            )
        }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        let planned: [RankingPlannedTask] = visiblePageLines(forDayKey: todayKey).compactMap { line in
            guard line.kind == .task,
                  let taskID = line.taskID,
                  isPageLineCompleted(line) == false
            else {
                return nil
            }
            return RankingPlannedTask(
                taskID: latestTaskID(for: taskID),
                dayKey: line.dayKey,
                startsAt: line.startsAt,
                minutes: line.minutes
            )
        }
        let ids = TaskUsageRankingService.rank(
            candidates: candidates,
            starts: starts,
            planned: planned,
            pinnedTaskIDs: pinnedTaskIDs,
            excluding: excludedIDs,
            now: now,
            calendar: calendar,
            limit: limit
        )
        return ids.compactMap { taskByID[$0] }
    }

    var archivedTasks: [TaskNode] {
        // SwiftData can merge sibling-context changes into existing @Model
        // instances without emitting an Observation change for each field.
        // The value-semantic task revision guarantees archive projections
        // invalidate even when the visible tree itself does not change.
        _ = taskReadModelRevision
        return tasks
            .filter { $0.deletedAt == nil && $0.isArchivedForLifecycle }
            .sorted { lhs, rhs in
                let lhsArchivedAt = lhs.archivedAt ?? .distantPast
                let rhsArchivedAt = rhs.archivedAt ?? .distantPast
                if lhsArchivedAt != rhsArchivedAt {
                    return lhsArchivedAt > rhsArchivedAt
                }
                if lhs.title.localizedStandardCompare(rhs.title) != .orderedSame {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
                return lhs.id < rhs.id
            }
    }

    func hasArchivedAncestor(for task: TaskNode) -> Bool {
        ancestorTaskIDs(for: task.id).contains { taskByID[$0]?.isArchivedForLifecycle == true }
    }

    func task(for id: UUID) -> TaskNode? {
        taskByID[id]
    }

    func rootTasks() -> [TaskNode] {
        taskTreeReadIndex.rootTaskIDs.compactMap { taskByID[$0] }
    }

    func taskCategory(for id: UUID?) -> TaskCategory? {
        guard let id else { return nil }
        return taskCategoryByID[id]
    }

    func rootTask(for task: TaskNode) -> TaskNode {
        ancestorTaskIDs(for: task.id).last.flatMap { taskByID[$0] } ?? task
    }

    func effectiveCategory(for task: TaskNode) -> TaskCategory? {
        let root = rootTask(for: task)
        return taskCategory(for: taskCategoryIDByRootTaskID[root.id])
    }

    func children(of task: TaskNode) -> [TaskNode] {
        (taskTreeReadIndex.visibleChildIDsByParentID[task.id] ?? []).compactMap { taskByID[$0] }
    }

    var visibleTaskCount: Int {
        taskTreeReadIndex.visibleTaskCount
    }

    func visibleChildCount(for taskID: UUID) -> Int {
        taskTreeReadIndex.visibleChildCount(for: taskID)
    }

    func validParentTasks(for taskID: UUID?) -> [TaskNode] {
        let ownIDs = taskID.map { TaskTreeService.subtreeIDs(of: $0, tasks: tasks) } ?? []
        return visibleTasks.filter { ownIDs.contains($0.id) == false }
    }

    /// In the order of the tree.
    private var visibleTasks: [TaskNode] {
        taskTreeReadIndex.searchEntries.compactMap { taskByID[$0.taskID] }
    }

    func preferredTaskIDForSelection() -> UUID? {
        activeSegments.first(where: { taskByID[$0.taskID] != nil })?.taskID ??
            suggestedTasks.first?.id
    }

    func hasActiveTimer(inTaskSubtree taskID: UUID) -> Bool {
        taskIDsWithActiveTimerInSubtree().contains(taskID)
    }

    /// Task IDs whose subtree contains an active timer or active pomodoro run.
    ///
    /// Rows evaluate this per body pass (swipe-action availability), so the
    /// per-task ancestor walk is cached and keyed by both the task-tree
    /// revision and the ledger revision; either invalidates the index.
    func taskIDsWithActiveTimerInSubtree() -> Set<UUID> {
        if let cached = taskIDsWithActiveTimerInSubtreeCache,
           cached.taskRevision == taskReadModelRevision,
           cached.analyticsRevision == analyticsRevision
        {
            return cached.taskIDs
        }
        let activeRunTaskIDs = Set(activeSegments.map(\.taskID))
            .union(pomodoroRuns.filter(\.isOpen).map(\.taskID))
        let taskIDs = activeRunTaskIDs.union(activeRunTaskIDs.flatMap(ancestorTaskIDs))
        taskIDsWithActiveTimerInSubtreeCache = (
            taskRevision: taskReadModelRevision,
            analyticsRevision: analyticsRevision,
            taskIDs: taskIDs
        )
        return taskIDs
    }

    func taskTreeSections(expandedTaskIDs: Set<UUID>) -> [TaskTreeSection] {
        taskTreeReadIndex.sections(expandedTaskIDs: expandedTaskIDs)
    }

    /// Opens the ancestors and the category of a task in a list that shows the tree.
    func reveal(_ taskID: UUID, expandedTaskIDs: inout Set<UUID>, collapsedSectionIDs: inout Set<String>) {
        guard let task = task(for: taskID) else { return }
        expandedTaskIDs.formUnion(ancestorTaskIDs(for: taskID))
        let rootID = rootTask(for: task).id
        if let section = taskTreeReadIndex.sections.first(where: { $0.rootTaskIDs.contains(rootID) }) {
            collapsedSectionIDs.remove(section.id)
        }
    }

    func taskSearchResults(matching query: String) -> [TaskNode] {
        taskTreeReadIndex.taskIDs(matching: query).compactMap { taskByID[$0] }
    }

    /// Tasks-page row supplements (recurrence role + quantity progress).
    /// Built once per task-read-model revision: every input (recurrence
    /// rules/occurrences, quantity goals/entries, visibility) changes only
    /// through the task domain refresh, which bumps `taskReadModelRevision`.
    /// Rebuilds cost a full pass over all visible tasks, so repeated body
    /// evaluations of the Tasks page reuse the cached projection.
    func taskManagementRowSupplementProjection()
        -> TaskManagementRowSupplementProjection
    {
        if let cached = taskManagementRowSupplementProjectionCache,
           cached.revision == taskReadModelRevision
        {
            return cached.projection
        }
        let projection = TaskManagementRowSupplementProjection(store: self)
        taskManagementRowSupplementProjectionCache = (
            revision: taskReadModelRevision,
            projection: projection
        )
        return projection
    }

    func path(for task: TaskNode) -> String {
        taskPathByID[task.id] ?? task.title
    }

    func parentPath(for task: TaskNode) -> String? {
        guard let path = taskParentPathByID[task.id], !path.isEmpty else { return nil }
        return path
    }

    func taskIdentityPresentation(for task: TaskNode) -> TaskIdentityPresentation {
        // The identity index is intentionally Observation-ignored. Track its
        // value-semantic revision so any row consuming a cached presentation
        // refreshes after sibling-context task edits are merged.
        _ = taskReadModelRevision
        return taskTreeIndexes.taskIdentityPresentation(for: task.id) ?? TaskIdentityPresentation(
            id: task.id,
            title: task.title,
            parentPath: nil,
            fullPath: task.title,
            visual: TaskVisualPresentation(
                iconName: task.iconName,
                colorHex: task.colorHex
            )
        )
    }

    var taskByID: [UUID: TaskNode] {
        taskTreeIndexes.taskByID
    }

    var childrenByParentID: [UUID?: [TaskNode]] {
        taskTreeIndexes.childrenByParentID
    }

    var taskPathByID: [UUID: String] {
        taskTreeIndexes.taskPathByID
    }

    var taskParentPathByID: [UUID: String] {
        taskTreeIndexes.taskParentPathByID
    }

    /// Rebuilds every facade task lookup, then the tree and forecast indexes
    /// that depend on both tasks and categories.
    func rebuildTaskIndexes() {
        taskTreeIndexes = TaskTreeService.indexes(tasks: tasks)
        visibleTaskIDs = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)
        trackableTaskIDs = TaskTrackingAvailabilityService.directWorkTaskIDs(
            tasks: tasks,
            recurrenceRules: taskRecurrenceRules
        ).subtracting(taskIDsWithIncompleteRecurrence)
        latestDailyTaskIDByEarlierID = TaskTrackingAvailabilityService
            .latestDailyTaskIDByEarlierID(taskRecurrenceOccurrences)
        todayHeatmapRecurrenceProjection = TodayHeatmapRecurrenceProjection(
            taskIDs: Set(taskByID.keys),
            ownerByGeneratedID: Dictionary(
                taskRecurrenceOccurrences.map { ($0.generatedTaskID, $0.templateTaskID) },
                uniquingKeysWith: { first, _ in first }
            ),
            incompleteTemplateTaskIDs: incompleteRecurrenceTemplateTaskIDs,
            incompleteGeneratedTaskIDs: incompleteRecurrenceGeneratedTaskIDs
        )
        rebuildTaskCategoryIndexes()
        rebuildTaskTreeReadIndex()
        rebuildForecastEligibilityIndex()
        taskReadModelRevision &+= 1
    }

    private func rebuildTaskCategoryIndexes() {
        taskCategoryByID = taskCategories.visibleDeduplicatedByID().latestByID()
        taskCategoryIDByRootTaskID = taskCategoryAssignments
            .logicalWinners(by: \.taskID)
            .compactMapValues { $0.deletedAt == nil ? $0.categoryID : nil }
    }

    func taskAndDescendantIDs(for taskID: UUID) -> Set<UUID> {
        TaskTreeService.withDescendants([taskID], childrenByParentID: childrenByParentID)
    }

    func forecastEligibleTaskIDs() -> Set<UUID> {
        forecastEligibleTaskIDCache
    }

    /// Whether a daily task, or an earlier day of it, leaves the forecast to
    /// the latest day.
    func isForecastOnTodaysTask(_ task: TaskNode) -> Bool {
        guard isTaskRecurrenceTemplate(task) || latestDailyTaskIDByEarlierID[task.id] != nil else { return false }
        let rootID = ancestorTaskIDs(for: task.id).last ?? task.id
        return taskCategory(for: taskCategoryIDByRootTaskID[rootID])?.includesInForecast ?? true
    }

    private func rebuildForecastEligibilityIndex() {
        let eligibleTaskIDs = trackableTaskIDs.subtracting(latestDailyTaskIDByEarlierID.keys)
        forecastEligibleTaskIDCache = rootTasks().reduce(into: Set<UUID>()) { result, root in
            let includesInForecast = taskCategory(for: taskCategoryIDByRootTaskID[root.id])?.includesInForecast ?? true
            guard includesInForecast else { return }
            result.formUnion(taskAndDescendantIDs(for: root.id).intersection(eligibleTaskIDs))
        }
    }

    private func rebuildTaskTreeReadIndex() {
        let nextIndex = TaskTreeService.readIndex(
            indexes: taskTreeIndexes,
            visibleTaskIDs: visibleTaskIDs,
            categories: taskCategories,
            categoryIDByRootTaskID: taskCategoryIDByRootTaskID
        )
        if nextIndex != taskTreeReadIndex { taskTreeReadIndex = nextIndex }
    }
}
