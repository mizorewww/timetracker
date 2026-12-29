import Foundation
import SwiftData

nonisolated enum CommittedMutationLiveActivityProjection:
    Equatable,
    Sendable
{
    case inactive
    case active(LiveActivityTimer)

    /// Shows the timer that has run the longest. `activeSegments` are in ledger
    /// order.
    static func materialize(
        activeSegments: [TimeSegment],
        focusEndBySessionID: [UUID: Date],
        indexes: TaskTreeIndexes,
        now: Date
    ) -> Self {
        guard let segment = activeSegments.first(where: { $0.startedAt <= now }) else { return .inactive }
        let task = indexes.taskByID[segment.taskID]
        let visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        return .active(LiveActivityTimer(
            segmentID: segment.id,
            taskTitle: SystemSurfaceLimits.title(task?.title ?? AppStrings.activeTimers),
            taskPath: SystemSurfaceLimits.path(indexes.taskParentPathByID[segment.taskID] ?? ""),
            iconName: visual.symbolName,
            colorHex: visual.colorHex,
            startedAt: segment.startedAt,
            endsAt: focusEndBySessionID[segment.sessionID]
        ))
    }
}

/// One value snapshot of the committed store for every external system
/// surface. Retaining a failed generation never retains its ModelContext.
nonisolated struct CommittedMutationSystemProjectionMaterialization:
    Sendable
{
    let widgetSnapshot: WidgetSnapshot
    let watchSnapshot: WatchStateSnapshot
    let liveActivity: CommittedMutationLiveActivityProjection
    var phaseEnd: PomodoroPhaseEnd?
    var taskReminders: [ScheduledTaskReminder] = []
}

/// Reads one fresh generation of committed SwiftData facts on its dedicated
/// model executor, then materializes the immutable Widget, Watch, Live
/// Activity and notification values on that same executor.
///
/// The actor deliberately retains neither its input models nor its output DTO.
/// A caller can therefore replace it together with a `ModelContainer` without
/// allowing a cached generation to cross container boundaries.
@ModelActor
actor CommittedMutationSystemSurfaceMaterializer {
    /// Usage ranking for compact surfaces considers this many recent days.
    static let activityWindowDays = 90

    func materialize(
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> CommittedMutationSystemProjectionMaterialization {
        let catalog = try TrackableTaskCatalog(context: modelContext)
        let ledger = SwiftDataTimeTrackingRepository(context: modelContext)
        let segments = try activitySegments(in: ledger, now: now, calendar: calendar)
        let sessions = try ledger.sessions(ids: Set(segments.map(\.sessionID)))
        let preferences = try modelContext
            .fetch(FetchDescriptor<SyncedPreference>())
            .deduplicatedByID()

        let readableSegments = catalog.readableSegments(segments, sessions: sessions)

        let tree = catalog.tree
        let activityByTaskID = taskActivityByTaskID(
            segments: readableSegments
        )
        let activeSegments = readableSegments
            .filter { $0.endedAt == nil }
        let activeTaskIDs = Set(activeSegments.map(\.taskID))
        let latestRecurrenceTaskIDs = catalog.latestRecurrenceTaskIDByEarlierID
        let quickStartTaskIDs = quickStartTaskIDs(
            preferences: preferences
        ).map { latestRecurrenceTaskIDs[$0] ?? $0 }
        let availableTasks = catalog.trackableTasks.filter {
            latestRecurrenceTaskIDs[$0.id] == nil || activeTaskIDs.contains($0.id)
        }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        let suggestedTasks = availableTasks.filter {
            $0.isStartDayInFuture(on: todayKey) == false || activeTaskIDs.contains($0.id)
        }
        let rankedTasks = TaskUsageRankingService.rankedTasks(
            availableTasks: availableTasks,
            activityByTaskID: activityByTaskID
        )
        let rankedSuggestedTasks = TaskUsageRankingService.rankedTasks(
            availableTasks: suggestedTasks,
            activityByTaskID: activityByTaskID
        )
        let availableTaskByID = availableTasks.latestByID()
        let pinnedTasks = quickStartTaskIDs.compactMap { availableTaskByID[$0] }.deduplicatedByID()
        let quickStartTasks = pinnedTasks + TaskUsageRankingService.frequentRecentTasks(
            availableTasks: suggestedTasks,
            rankedTasks: rankedSuggestedTasks,
            activityByTaskID: activityByTaskID,
            excluding: Set(pinnedTasks.map(\.id)),
            limit: SystemSurfaceLimits.maximumQuickStartTasks - pinnedTasks.count
        )
        // Also those whose time is up.
        let phases: [OpenPhase] = try SwiftDataPomodoroRepository(context: modelContext, timeRepository: ledger)
            .activeRuns()
            .compactMap { run in run.phaseDeadline.map { (run, $0) } }
        let focusEndBySessionID = Dictionary(
            phases.compactMap { phase in phase.run.sessionID.map { ($0, phase.end) } },
            uniquingKeysWith: min
        )
        let widgetSnapshot = WidgetSnapshotProjection.snapshot(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            taskByID: tree.taskByID,
            taskParentPathByID: tree.taskParentPathByID,
            recentTasks: quickStartTasks.filter { activeTaskIDs.contains($0.id) == false },
            generatedAt: now
        )
        let watchSnapshot = WatchStateProjectionService().snapshot(
            widgetSnapshot: widgetSnapshot,
            rankedTasks: rankedTasks,
            quickStartTasks: quickStartTasks,
            taskParentPathByID: tree.taskParentPathByID
        )
        let liveActivity = CommittedMutationLiveActivityProjection.materialize(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            indexes: tree,
            now: now
        )
        let reminders = try taskReminders(catalog: catalog, now: now, calendar: calendar)
        return CommittedMutationSystemProjectionMaterialization(
            widgetSnapshot: widgetSnapshot,
            watchSnapshot: watchSnapshot,
            liveActivity: liveActivity,
            phaseEnd: phaseEnd(phases, tree: tree, now: now),
            taskReminders: reminders
        )
    }

    private typealias OpenPhase = (run: PomodoroRun, end: Date)

    private func phaseEnd(_ phases: [OpenPhase], tree: TaskTreeIndexes, now: Date) -> PomodoroPhaseEnd? {
        guard let phase = phases.filter({ $0.end > now }).min(by: { $0.end < $1.end }) else { return nil }
        let isBreak = phase.run.state == .shortBreak || phase.run.state == .longBreak
        return PomodoroPhaseEnd(
            title: AppStrings.localized(isBreak ? "pomodoro.breakEnded" : "pomodoro.focusEnded"),
            taskTitle: tree.taskByID[phase.run.taskID]?.title ?? AppStrings.localized("task.unavailable"),
            date: phase.end
        )
    }

    private func taskReminders(
        catalog: TrackableTaskCatalog,
        now: Date,
        calendar: Calendar
    ) throws -> [ScheduledTaskReminder] {
        let taskRepository = SwiftDataTaskRepository(context: modelContext)
        let categoryTitleByID = try Dictionary(
            uniqueKeysWithValues: taskRepository.categories().map { ($0.id, $0.title) }
        )
        let categoryTitleByRootTaskID: [UUID: String] = try taskRepository.categoryAssignments()
            .logicalWinners(by: \.taskID)
            .compactMapValues { assignment in
                guard assignment.deletedAt == nil else { return nil }
                return categoryTitleByID[assignment.categoryID]
            }

        let canonicalTaskByID = Dictionary(uniqueKeysWithValues: catalog.canonicalTaskRows.map { ($0.id, $0) })
        let allRules = try modelContext
            .fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
        let allOccurrences = try modelContext
            .fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
            .visibleDeduplicatedByID()

        let activeRules = allRules.filter(\.isEnabled)
        let templateTaskIDs = Set(activeRules.map(\.templateTaskID))
            .union(catalog.recurrence.incompleteTemplateTaskIDs)
        let skippedTaskIDs = Set(allOccurrences.filter { $0.skippedAt != nil }.map(\.generatedTaskID))

        var occurrenceByRuleAndDayKey: [UUID: [String: TaskRecurrenceOccurrence]] = [:]
        for occurrence in allOccurrences {
            occurrenceByRuleAndDayKey[occurrence.ruleID, default: [:]][occurrence.occurrenceDayKey] = occurrence
        }

        func projectBody(for task: TaskNode) -> String {
            let parentPath = catalog.tree.taskParentPathByID[task.id] ?? ""
            if parentPath.isEmpty == false {
                return parentPath
            }
            return categoryTitleByRootTaskID[task.id] ?? ""
        }

        var candidates: [ScheduledTaskReminder] = []

        // 1. Ordinary tasks (and non-template tasks with explicit reminders).
        for task in catalog.tree.tasksInTreeOrder {
            guard templateTaskIDs.contains(task.id) == false,
                  catalog.visibleTaskIDs.contains(task.id),
                  task.isCompleted == false,
                  skippedTaskIDs.contains(task.id) == false,
                  let remindAt = task.remindAt,
                  remindAt > now
            else {
                continue
            }
            candidates.append(ScheduledTaskReminder(
                identifier: TaskReminderNotification.identifierPrefix + task.id.uuidString,
                taskID: task.id,
                title: task.title,
                body: projectBody(for: task),
                date: remindAt,
                timeZoneIdentifier: calendar.timeZone.identifier
            ))
        }

        // 2. Active recurrence templates with a reminder time.
        for rule in activeRules {
            guard catalog.visibleTaskIDs.contains(rule.templateTaskID),
                  let template = catalog.tree.taskByID[rule.templateTaskID],
                  template.isCompleted == false,
                  let templateRemindAt = template.remindAt,
                  let schedule = TaskRecurrenceSchedule(rule: rule)
            else {
                continue
            }

            var ruleCalendar = Calendar(identifier: .gregorian)
            ruleCalendar.locale = Locale(identifier: "en_US_POSIX")
            ruleCalendar.timeZone = schedule.timeZone
            let timeParts = ruleCalendar.dateComponents([.hour, .minute], from: templateRemindAt)
            let remindStartDayKey = TaskRecurrenceDayKey.value(for: templateRemindAt, timeZone: schedule.timeZone)
            let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
            let searchStartDayKey = max(remindStartDayKey, todayKey)
            let occurrencesForRule = occurrenceByRuleAndDayKey[rule.id] ?? [:]
            let body = projectBody(for: template)

            for dayKey in schedule.occurrenceDayKeys(startingFrom: searchStartDayKey)
                .prefix(TaskReminderNotification.maximumScheduledReminders)
            {
                guard let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: schedule.timeZone),
                      let fireDate = ruleCalendar.date(
                          bySettingHour: timeParts.hour ?? 0,
                          minute: timeParts.minute ?? 0,
                          second: 0,
                          of: startOfDay
                      ),
                      fireDate > now
                else {
                    continue
                }

                let targetTaskID: UUID
                if let occurrence = occurrencesForRule[dayKey] {
                    if occurrence.skippedAt != nil {
                        continue
                    }
                    if let generated = canonicalTaskByID[occurrence.generatedTaskID] {
                        if generated.deletedAt != nil
                            || generated.isCompleted
                            || catalog.visibleTaskIDs.contains(generated.id) == false
                        {
                            continue
                        }
                        targetTaskID = generated.id
                    } else {
                        targetTaskID = template.id
                    }
                } else {
                    targetTaskID = template.id
                }

                candidates.append(ScheduledTaskReminder(
                    identifier: "\(TaskReminderNotification.identifierPrefix)\(template.id.uuidString).\(dayKey)",
                    taskID: targetTaskID,
                    title: template.title,
                    body: body,
                    date: fireDate,
                    timeZoneIdentifier: schedule.timeZone.identifier
                ))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            return lhs.identifier < rhs.identifier
        }
        return Array(candidates.prefix(TaskReminderNotification.maximumScheduledReminders))
    }

    /// Running segments plus every segment that ended inside the activity
    /// window. The window bounds usage ranking, so a timer start or stop never
    /// reads the whole ledger history.
    private func activitySegments(
        in ledger: SwiftDataTimeTrackingRepository,
        now: Date,
        calendar: Calendar
    ) throws -> [TimeSegment] {
        let windowStart = calendar.date(
            byAdding: .day,
            value: -Self.activityWindowDays,
            to: calendar.startOfDay(for: now)
        ) ?? now
        // A clock of another device may be ahead, so a running segment can
        // start after `now`, where the range does not reach.
        return try ledger.activeSegments()
            + ledger.segments(from: windowStart, to: now, now: now).filter { $0.endedAt != nil }
    }

    private func taskActivityByTaskID(
        segments: [TimeSegment]
    ) -> [UUID: TaskLedgerActivitySummary] {
        segments.reduce(into: [:]) { activityByTaskID, segment in
            let activity = activityByTaskID[segment.taskID]
            activityByTaskID[segment.taskID] =
                TaskLedgerActivitySummary(
                    segmentCount: (activity?.segmentCount ?? 0) + 1,
                    lastStartedAt: max(
                        activity?.lastStartedAt ?? .distantPast,
                        segment.startedAt
                    )
                )
        }
    }

    private func quickStartTaskIDs(
        preferences: [SyncedPreference]
    ) -> [UUID] {
        let key = AppPreferenceKey.quickStartTaskIDs.rawValue
        guard let preference = preferences.logicalWinners(by: \.key)[key],
              preference.deletedAt == nil,
              let values = try? JSONDecoder().decode([String].self, from: Data(preference.valueJSON.utf8))
        else {
            return []
        }
        return Array(values.compactMap(UUID.init(uuidString:)).prefix(SystemSurfaceLimits.maximumQuickStartTasks))
    }
}
