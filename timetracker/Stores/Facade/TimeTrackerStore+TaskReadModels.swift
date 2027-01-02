import Foundation

nonisolated struct TaskSubtaskProgress: Equatable, Hashable, Sendable {
    let completedCount: Int
    let totalCount: Int

    var label: String {
        "\(completedCount)/\(totalCount)"
    }

    var spokenLabel: String {
        String(format: AppStrings.localized("tasks.subtaskProgressFormat"), completedCount, totalCount)
    }
}

struct TaskListSectionPartition: Equatable {
    let openRootTaskIDs: [UUID]
    let completedRootTaskIDs: [UUID]
}

struct TaskDeletionImpact: Equatable {
    let subtaskCount: Int
    let hasTimeRecords: Bool
}

struct TaskRowActionTarget {
    /// The task shown by the row (for a repeating task, the template).
    let displayTask: TaskNode
    /// The task that starting/stopping a timer and completing act on.
    let actionTask: TaskNode
    /// True only when repeating is actively enabled.
    let isRepeating: Bool
}

extension TimeTrackerStore {
    func isTaskAvailableForTracking(_ task: TaskNode) -> Bool {
        trackableTaskIDs.contains(task.id)
    }

    func canRecordTime(forTaskID taskID: UUID) -> Bool {
        taskID == TimeSession.unassignedTaskID || recordableTaskIDs.contains(taskID)
    }

    /// The same time on the day a repeating task was for, or else on `day`, when that day is over.
    func recordDate(forTaskID taskID: UUID?, on day: Date? = nil, at time: Date) -> Date {
        let timeZone = TimeZone.autoupdatingCurrent
        let taskDay = taskID.flatMap { taskDomainStore.recurrence.occurrence(ofTask: $0)?.occurrenceDayKey }
            .flatMap { TaskRecurrenceDayKey.date(from: $0, timeZone: timeZone) }
        let calendar = Calendar.current
        guard let day = taskDay ?? day, calendar.compare(day, to: time, toGranularity: .day) == .orderedAscending else { return time }
        let clock = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: 0, of: day) ?? day
    }

    /// Why a record that starts then cannot go to the task, or nil if it can. A
    /// running one needs a task that can be timed.
    func recordProblem(taskID: UUID, startedAt: Date, isRunning: Bool = false) -> String? {
        _ = taskReadModelRevision
        do {
            let task = try RecordTaskRule(taskByID: taskByID, recurrence: taskDomainStore.recurrence).task(for: taskID, startingAt: startedAt)
            guard isRunning, let task, isTaskAvailableForTracking(task) == false else { return nil }
            return AppStrings.localized((task.isCompleted ? TaskTrackingObstacle.completed : .archived).rawValue)
        } catch {
            return error.localizedDescription
        }
    }

    func isTaskVisible(_ task: TaskNode) -> Bool {
        visibleTaskIDs.contains(task.id)
    }

    func isTaskRecurrenceTemplate(_ task: TaskNode) -> Bool {
        _ = taskReadModelRevision
        return incompleteRecurrenceTemplateTaskIDs.contains(task.id) ||
            taskRecurrenceRules.contains { $0.templateTaskID == task.id && $0.isEnabled }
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
    /// timed except earlier occurrences of a repeating task and tasks whose
    /// start day is still in the future.
    var suggestedTasks: [TaskNode] {
        let todayKey = TaskRecurrenceDayKey.value(for: Date(), timeZone: .autoupdatingCurrent)
        return TaskRankingInput.suggested(trackableTasks, recurrence: taskDomainStore.recurrence, todayKey: todayKey)
    }

    /// The task to offer for one remembered from before: a repeating task moves
    /// on to its latest occurrence.
    func latestTaskID(for taskID: UUID) -> UUID {
        taskDomainStore.recurrence.workTaskID(for: taskID)
    }

    /// The task that repeats, of which the given one is a day, or the task itself.
    func repeatingTaskID(for taskID: UUID) -> UUID {
        taskDomainStore.recurrence.repeatingTaskID(for: taskID)
    }

    func isSameTask(_ taskID: UUID?, _ other: UUID?) -> Bool {
        taskDomainStore.recurrence.isSameTask(taskID, other)
    }

    /// The task the timer and the tick of a page line act on.
    func workTask(of line: PageLine) -> TaskNode? {
        _ = taskReadModelRevision
        return line.workTaskID(in: taskDomainStore.recurrence).flatMap { taskByID[$0] }
    }

    /// The page a line opens: the one of the task it names, unless that acts on
    /// another day than the line does. Nil where the task has nothing on the day of the line.
    func pageTaskID(of line: PageLine) -> UUID? {
        guard let taskID = line.taskID, let workTask = workTask(of: line) else { return line.taskID }
        if latestTaskID(for: taskID) == workTask.id { return taskID }
        return taskDomainStore.recurrence.isRepeating(workTask.id) ? nil : workTask.id
    }

    /// Read-only recurrence summary of a template task for pages: localized
    /// rule text and latest generated occurrence ID and skip state.
    func recurrenceSummary(forTemplateTaskID templateTaskID: UUID) -> TaskRecurrenceSummary? {
        _ = taskReadModelRevision
        guard let rule = taskRecurrenceRules.first(where: { $0.templateTaskID == templateTaskID }),
              let schedule = TaskRecurrenceSchedule(rule: rule)
        else {
            return nil
        }
        let latest = taskDomainStore.recurrence.latestOccurrence(of: templateTaskID)
        return TaskRecurrenceSummary(
            summaryText: schedule.summaryText(),
            isEnabled: rule.isEnabled,
            latestOccurrenceTaskID: latest?.generatedTaskID,
            latestOccurrenceDayKey: latest?.occurrenceDayKey,
            isLatestOccurrenceSkipped: latest?.skippedAt != nil
        )
    }

    /// The day that the page of a repeating task acts on.
    func occurrenceDay(shownFor taskID: UUID) -> String? {
        taskDomainStore.recurrence.occurrence(ofTask: latestTaskID(for: taskID))?.occurrenceDayKey
    }

    /// Whether the task is a skipped day of a repeating one.
    func isSkipped(_ task: TaskNode) -> Bool {
        taskDomainStore.recurrence.occurrence(ofTask: task.id)?.skippedAt != nil
    }

    /// Whether the line is of a skipped day, on which nothing of it was done.
    func isSkipped(_ line: PageLine) -> Bool {
        line.taskID.flatMap { skip(of: $0, on: line.dayKey) } != nil && isPageLineCompleted(line) == false
    }

    /// For a day of a task that repeats, or its latest one. A day that is done is not skipped.
    func occurrenceSkip(for task: TaskNode) -> TaskOccurrenceSkip? {
        let recurrence = taskDomainStore.recurrence
        guard let occurrence = recurrence.occurrence(ofTask: task.id) ?? recurrence.latestOccurrence(of: task.id),
              let day = self.task(for: occurrence.generatedTaskID), recurrence.isRepeating(occurrence.templateTaskID),
              occurrence.skippedAt != nil || day.isCompleted == false
        else { return nil }
        return TaskOccurrenceSkip(taskID: day.id, dayKey: occurrence.occurrenceDayKey, isSkipped: occurrence.skippedAt != nil)
    }

    /// What takes the line from its day when it is the only plan of a repeating
    /// task there. Just removed, the task would wait again to be planned.
    func occurrenceSkip(of line: PageLine) -> TaskOccurrenceSkip? {
        guard isPageLineCompleted(line) == false, let taskID = line.taskID, let task = workTask(of: line),
              visiblePageLines(forDayKey: line.dayKey).count(where: { workTask(of: $0)?.id == task.id }) == 1
        else { return nil }
        if case let .missing(rule) = taskDomainStore.recurrence.day(of: taskID, on: line.dayKey, isPlanned: true) {
            return TaskOccurrenceSkip(taskID: rule.templateTaskID, dayKey: line.dayKey, isSkipped: false)
        }
        return occurrenceSkip(for: task).flatMap { $0.isSkipped == false && $0.dayKey == line.dayKey ? $0 : nil }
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
        let windowStart = now.addingTimeInterval(-Double(TaskUsageRankingService.historyWindowDays) * 86400)
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        let input = TaskRankingInput(
            trackableTasks: trackableTasks,
            pinnedTaskIDs: pinnedTaskIDs,
            starts: ledgerDomainStore.segmentSnapshotByID.values
                .filter { $0.startedAt <= now && $0.startedAt >= windowStart && ledgerDomainStore.isReadable($0) }
                .map { ($0.taskID, $0.startedAt) },
            lines: visiblePageLines(forDayKey: todayKey),
            taskByID: taskByID,
            recurrence: taskDomainStore.recurrence,
            todayKey: todayKey
        )
        let ids = TaskUsageRankingService.rank(
            candidates: input.candidates,
            starts: input.starts,
            planned: input.planned,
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

    /// A repeating task is one, however many days it has had.
    var visibleTaskCount: Int {
        _ = taskReadModelRevision
        let generated = incompleteRecurrenceGeneratedTaskIDs.union(taskRecurrenceOccurrences.map(\.generatedTaskID))
        return taskTreeReadIndex.searchEntries.count { generated.contains($0.taskID) == false }
    }

    /// Shared subtask completion count ("3/8") across all visible non-generated
    /// descendants, used identically by both the project list and the sidebar.
    func subtaskProgress(for taskID: UUID) -> TaskSubtaskProgress? {
        _ = taskReadModelRevision
        var pending = (taskTreeReadIndex.visibleChildIDsByParentID[taskID] ?? [])
            .filter { isGeneratedRecurrenceTask(taskID: $0) == false }
        guard pending.isEmpty == false else { return nil }
        var total = 0
        var completed = 0
        var visited = Set<UUID>()
        while let currentID = pending.popLast() {
            guard visited.insert(currentID).inserted,
                  let child = taskByID[currentID]
            else { continue }
            total += 1
            if rowActionTarget(for: child).actionTask.isCompleted { completed += 1 }
            let next = (taskTreeReadIndex.visibleChildIDsByParentID[currentID] ?? [])
                .filter { isGeneratedRecurrenceTask(taskID: $0) == false }
            pending.append(contentsOf: next)
        }
        guard total > 0 else { return nil }
        return TaskSubtaskProgress(completedCount: completed, totalCount: total)
    }

    /// Splits a section's root tasks into open tasks (preserving sort order)
    /// and completed tasks (newest completion first), shared by the project
    /// list and the sidebar. The project list keeps a row in its `place` until it is left.
    func partitionedRootTasks(
        in section: TaskTreeSection, place: (_ id: UUID, _ completedAt: Date?) -> Date? = { $1 }
    ) -> TaskListSectionPartition {
        _ = taskReadModelRevision
        var open: [UUID] = []
        var completed: [(id: UUID, completedAt: Date, index: Int)] = []
        for (index, id) in section.rootTaskIDs.enumerated() {
            guard let task = taskByID[id] else { continue }
            if let completedAt = place(id, rowActionTarget(for: task).actionTask.completedAt) {
                completed.append((id, completedAt, index))
            } else {
                open.append(id)
            }
        }
        completed.sort { lhs, rhs in
            if lhs.completedAt != rhs.completedAt {
                return lhs.completedAt > rhs.completedAt
            }
            return lhs.index < rhs.index
        }
        return TaskListSectionPartition(
            openRootTaskIDs: open,
            completedRootTaskIDs: completed.map(\.id)
        )
    }

    /// How many additional non-generated subtasks would be hidden when deleting
    /// `taskIDs`, and whether they have time records, which stay.
    func taskDeletionImpact(for taskIDs: [UUID]) -> TaskDeletionImpact {
        _ = taskReadModelRevision
        _ = analyticsRevision
        let uniqueIDs = Set(taskIDs)
        guard uniqueIDs.isEmpty == false else {
            return TaskDeletionImpact(subtaskCount: 0, hasTimeRecords: false)
        }
        let branchIDs = TaskTreeService.withDescendants(uniqueIDs, childrenByParentID: childrenByParentID)
        let subtaskCount = branchIDs
            .subtracting(uniqueIDs)
            .filter { isGeneratedRecurrenceTask(taskID: $0) == false }
            .count
        return TaskDeletionImpact(
            subtaskCount: subtaskCount, hasTimeRecords: ledgerDomainStore.segments(forTaskIDs: branchIDs).isEmpty == false
        )
    }

    /// Live cumulative tracked seconds for `taskID` and its descendants at
    /// `now`. Uses the cached rollup when no timer runs in the subtree.
    func liveWorkedSeconds(for taskID: UUID, at now: Date) -> Int {
        guard hasActiveTimer(inTaskSubtree: taskID) else {
            return rollup(for: taskID)?.workedSeconds ?? 0
        }
        let branchIDs = taskAndDescendantIDs(for: taskID)
        return ledgerDomainStore.segments(forTaskIDs: branchIDs).reduce(0) { total, segment in
            total + TrackedTimePolicy.elapsedSeconds(startedAt: segment.startedAt, endedAt: segment.endedAt, now: now)
        }
    }

    /// A row of a repeating task acts on its latest occurrence. One that shows
    /// a certain day, like the page of that day, acts on that day.
    func rowActionTarget(for task: TaskNode) -> TaskRowActionTarget {
        _ = taskReadModelRevision
        let recurrence = taskDomainStore.recurrence
        return TaskRowActionTarget(
            displayTask: task,
            actionTask: taskByID[recurrence.actionTaskID(for: task.id)] ?? task,
            isRepeating: recurrence.isRepeating(task.id)
        )
    }

    /// Visible favorite tasks backed by `quickStartTaskIDs`, deduplicating
    /// repeating templates/occurrences in order.
    func visibleFavoriteActionTargets() -> [TaskRowActionTarget] {
        _ = taskReadModelRevision
        var seenDisplayIDs = Set<UUID>()
        var result: [TaskRowActionTarget] = []
        for id in quickStartTaskIDs {
            guard let task = taskByID[repeatingTaskID(for: id)],
                  isTaskVisible(task) else { continue }
            let target = rowActionTarget(for: task)
            guard seenDisplayIDs.insert(target.displayTask.id).inserted else { continue }
            result.append(target)
        }
        return result
    }

    func isFavorited(_ target: TaskRowActionTarget) -> Bool {
        quickStartTaskIDs.contains(latestTaskID(for: target.displayTask.id))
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

    /// What was finished comes last, in the tree of a picker too.
    func taskTreeSections(expandedTaskIDs: Set<UUID>) -> [TaskTreeSection] {
        taskTreeReadIndex.sections(expandedTaskIDs: expandedTaskIDs, order: openFirst)
    }

    func openFirst(_ taskIDs: [UUID]) -> [UUID] {
        let isCompleted = { (id: UUID) in self.taskByID[id]?.isCompleted == true }
        return taskIDs.filter { isCompleted($0) == false } + taskIDs.filter(isCompleted)
    }

    /// Opens the ancestors and the category of a task in a list that shows the tree.
    func reveal(_ taskID: UUID, expandedTaskIDs: inout Set<UUID>, collapsedSectionIDs: inout Set<String>) {
        guard let task = task(for: taskID) else { return }
        expandedTaskIDs.formUnion(ancestorTaskIDs(for: taskID))
        if let section = treeSection(of: task) { collapsedSectionIDs.remove(section.id) }
    }

    /// The category, or the tasks without one, that shows `task` in the tree.
    func treeSection(of task: TaskNode) -> TaskTreeSection? {
        let rootID = rootTask(for: task).id
        return taskTreeReadIndex.sections.first { $0.rootTaskIDs.contains(rootID) }
    }

    func taskSearchResults(matching query: String) -> [TaskNode] {
        taskTreeReadIndex.taskIDs(matching: query).compactMap { taskByID[$0] }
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
            recurrenceRules: taskRecurrenceRules,
            recurrenceOccurrences: taskRecurrenceOccurrences
        ).subtracting(taskIDsWithIncompleteRecurrence)
        recordableTaskIDs = Set(tasks.map(\.id)).subtracting(incompleteRecurrenceTemplateTaskIDs)
            .subtracting(taskRecurrenceRules.filter(\.isEnabled).map(\.templateTaskID))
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
        taskCategoryIDByRootTaskID = taskCategoryAssignments.categoryIDByRootTaskID
    }

    func taskAndDescendantIDs(for taskID: UUID) -> Set<UUID> {
        TaskTreeService.withDescendants([taskID], childrenByParentID: childrenByParentID)
    }

    func forecastEligibleTaskIDs() -> Set<UUID> {
        forecastEligibleTaskIDCache
    }

    /// Whether a repeating template, or an earlier occurrence of it, leaves the
    /// forecast to the latest occurrence.
    func isForecastOnLatestOccurrence(_ task: TaskNode) -> Bool {
        guard isTaskRecurrenceTemplate(task) || latestTaskID(for: task.id) != task.id else { return false }
        let rootID = ancestorTaskIDs(for: task.id).last ?? task.id
        return taskCategory(for: taskCategoryIDByRootTaskID[rootID])?.includesInForecast ?? true
    }

    private func rebuildForecastEligibilityIndex() {
        let eligibleTaskIDs = trackableTaskIDs.filter { latestTaskID(for: $0) == $0 }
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
