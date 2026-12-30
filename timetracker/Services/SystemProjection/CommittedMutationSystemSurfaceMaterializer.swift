import Foundation
import SwiftData

nonisolated enum CommittedMutationLiveActivityProjection:
    Equatable,
    Sendable
{
    case inactive
    case active(LiveActivityTimer)

    static func materialize(
        activeSegments: [TimeSegment],
        rows: [SystemSurfaceTimerSnapshot],
        settlesAt: Date?,
        focusEndBySessionID: [UUID: Date],
        indexes: TaskTreeIndexes,
        titleSnapshotBySessionID: [UUID: String] = [:],
        previousTaskID: UUID? = nil,
        previousTaskTitle: String? = nil,
        latestTimerChange: (change: TimerChange, date: Date)? = nil,
        stoppedTitle: String? = nil,
        now: Date
    ) -> Self {
        guard let segment = activeSegments.filter({ $0.startedAt <= now }).current else { return .inactive }
        let current = TrackedTaskDisplay.resolve(
            taskID: segment.taskID,
            task: indexes.taskByID[segment.taskID],
            parentPath: indexes.taskParentPathByID[segment.taskID],
            titleSnapshot: titleSnapshotBySessionID[segment.sessionID]
        )
        let endsAt = focusEndBySessionID[segment.sessionID]
        // Focus timers are never undone from the Live Activity.
        let undo: LiveActivityTimer.Undo? = if endsAt == nil, let latestTimerChange {
            switch latestTimerChange.change {
            case let .start(segmentID) where segmentID == segment.id:
                .init(
                    kind: .start,
                    segmentID: segmentID,
                    taskTitle: SystemSurfaceLimits.title(current.title),
                    until: latestTimerChange.date.addingTimeInterval(TimerPlaces.hold)
                )
            case let .stop(segmentID):
                .init(
                    kind: .stop,
                    segmentID: segmentID,
                    taskTitle: SystemSurfaceLimits.title(stoppedTitle ?? ""),
                    until: latestTimerChange.date.addingTimeInterval(TimerPlaces.hold)
                )
            default:
                nil
            }
        } else {
            nil
        }
        return .active(LiveActivityTimer(
            segmentID: segment.id,
            taskTitle: SystemSurfaceLimits.title(current.title),
            taskPath: SystemSurfaceLimits.path(current.path),
            iconName: current.visual.symbolName,
            colorHex: current.visual.colorHex,
            startedAt: segment.startedAt,
            endsAt: endsAt,
            previousTaskID: previousTaskID,
            previousTaskTitle: previousTaskTitle.map(SystemSurfaceLimits.title),
            rows: rows.count > 1 ? rows.prefix(TimerPlaces.count + 1).map {
                var row = $0
                row.path = ""
                return row
            } : nil,
            runningCount: rows.running.count,
            settlesAt: settlesAt,
            undo: undo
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
    func materialize(
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> CommittedMutationSystemProjectionMaterialization {
        // Before the facts: an ID here must never be ahead of what it did.
        let processedCommandIDs = WatchProcessedCommandStore.load()
        let catalog = try TrackableTaskCatalog(context: modelContext)
        let ledger = SwiftDataTimeTrackingRepository(context: modelContext)
        let segments = try activitySegments(in: ledger, now: now, calendar: calendar)
        let sessions = try ledger.sessions(ids: Set(segments.map(\.sessionID)))
        let preferences = try modelContext
            .fetch(FetchDescriptor<SyncedPreference>())
            .deduplicatedByID()

        let readableSegments = catalog.readableSegments(segments, sessions: sessions)

        let tree = catalog.tree
        let activeSegments = readableSegments.filter { $0.endedAt == nil }
        let activeTaskIDs = Set(activeSegments.map(\.taskID))
        let quickStartTaskIDs = AppPreferenceValueSanitizer.quickStartTaskIDs(
            pinnedTaskIDs(preferences: preferences).map { catalog.recurrence.workTaskID(for: $0) }
        )
        let availableTasks = catalog.trackableTasks.filter {
            catalog.recurrence.workTaskID(for: $0.id) == $0.id || activeTaskIDs.contains($0.id)
        }
        let availableTaskByID = availableTasks.latestByID()
        let input = try TaskRankingInput(
            trackableTasks: catalog.trackableTasks,
            pinnedTaskIDs: quickStartTaskIDs,
            starts: readableSegments.map { ($0.taskID, $0.startedAt) },
            lines: plannedLines(now: now, calendar: calendar),
            taskByID: tree.taskByID,
            recurrence: catalog.recurrence,
            todayKey: TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        )
        let suggestions = TaskUsageRankingService.hourlySuggestions(
            candidates: input.candidates,
            starts: input.starts,
            planned: input.planned,
            pinnedTaskIDs: quickStartTaskIDs,
            excluding: activeTaskIDs,
            now: now,
            calendar: calendar
        )
        let rankedTaskIDs = TaskUsageRankingService.rank(
            candidates: availableTasks.map { RankingCandidateTask(id: $0.id, updatedAt: $0.updatedAt) },
            starts: input.starts,
            planned: input.planned,
            pinnedTaskIDs: [],
            excluding: [],
            now: now,
            calendar: calendar,
            limit: nil,
            fallbackLimit: nil
        )
        let rankedTasks = rankedTaskIDs.compactMap { availableTaskByID[$0] }

        // Deduplicated task metadata for all tasks referenced in 24h suggestions,
        // keeping the current slot's order first.
        var seenWidgetIDs = Set<UUID>()
        var widgetSuggestedTasks: [TaskNode] = []
        for slot in suggestions {
            for id in slot.taskIDs where seenWidgetIDs.insert(id).inserted {
                if let task = availableTaskByID[id] {
                    widgetSuggestedTasks.append(task)
                }
            }
        }

        // Also those whose time is up.
        let phases: [OpenPhase] = try SwiftDataPomodoroRepository(context: modelContext, timeRepository: ledger)
            .activeRuns()
            .compactMap { run in run.phaseDeadline.map { (run, $0) } }
        let focusEndBySessionID = Dictionary(
            phases.compactMap { phase in phase.run.sessionID.map { ($0, phase.end) } },
            uniquingKeysWith: min
        )
        let titleSnapshotBySessionID = sessions.reduce(into: [UUID: String]()) { result, session in
            if let title = session.titleSnapshot, title.isEmpty == false {
                result[session.id] = title
            }
        }
        let previousTimer = try previousTimerSnapshot(
            in: ledger,
            catalog: catalog,
            activeTaskIDs: activeTaskIDs,
            titleSnapshotBySessionID: titleSnapshotBySessionID,
            now: now
        )
        let recentTimers = readableSegments.filter {
            $0.startedAt <= now && $0.endedAt == nil || ($0.source != .manual && $0.endedAt! > now.addingTimeInterval(-86400))
        }
        // A start counts from the tap, also when it was dated back.
        let settlesAt = recentTimers.flatMap { [$0.startedAt, $0.createdAt, $0.endedAt ?? .distantPast] }
            .filter { $0 <= now && $0.addingTimeInterval(TimerPlaces.hold) > now }.max()?.addingTimeInterval(TimerPlaces.hold)
        let timerRows = TimerPlaces.rows(recentTimers, start: \.startedAt, end: \.endedAt)
            .prefix(SystemSurfaceLimits.maximumActiveTimers)
            .map { segment, isStopHeld in
                let display = TrackedTaskDisplay.resolve(
                    taskID: segment.taskID,
                    task: tree.taskByID[segment.taskID],
                    parentPath: tree.taskParentPathByID[segment.taskID],
                    titleSnapshot: titleSnapshotBySessionID[segment.sessionID]
                )
                return SystemSurfaceTimerSnapshot(
                    id: segment.id,
                    taskID: segment.taskID,
                    title: SystemSurfaceLimits.title(display.title),
                    path: SystemSurfaceLimits.path(display.path),
                    startedAt: segment.startedAt,
                    endsAt: focusEndBySessionID[segment.sessionID],
                    colorHex: display.visual.colorHex,
                    iconName: display.visual.symbolName,
                    stoppedAt: segment.endedAt,
                    isStopHeld: isStopHeld ? true : nil
                )
            }
        let widgetSnapshot = WidgetSnapshotProjection.snapshot(
            timers: timerRows,
            taskParentPathByID: tree.taskParentPathByID,
            recentTasks: widgetSuggestedTasks,
            suggestions: suggestions,
            previousTimer: previousTimer,
            settlesAt: settlesAt,
            generatedAt: now
        )
        let watchSnapshot = WatchStateProjectionService().snapshot(
            widgetSnapshot: widgetSnapshot,
            rankedTasks: rankedTasks,
            suggestions: suggestions,
            taskByID: tree.taskByID,
            taskParentPathByID: tree.taskParentPathByID,
            readableSegments: readableSegments,
            sessions: sessions,
            trackableTaskIDs: Set(catalog.trackableTasks.map(\.id)),
            processedCommandIDs: processedCommandIDs
        )
        let latestTimerChange = try ledger.latestTimerChange(at: now)
        var stoppedTitle: String?
        if case let .stop(segmentID) = latestTimerChange?.change,
           let stopped = readableSegments.first(where: { $0.id == segmentID })
        {
            stoppedTitle = TrackedTaskDisplay.resolve(
                taskID: stopped.taskID,
                task: tree.taskByID[stopped.taskID],
                parentPath: nil,
                titleSnapshot: titleSnapshotBySessionID[stopped.sessionID]
            ).title
        }
        let liveActivity = CommittedMutationLiveActivityProjection.materialize(
            activeSegments: activeSegments,
            rows: timerRows,
            settlesAt: settlesAt,
            focusEndBySessionID: focusEndBySessionID,
            indexes: tree,
            titleSnapshotBySessionID: titleSnapshotBySessionID,
            previousTaskID: previousTimer?.taskID,
            previousTaskTitle: previousTimer?.title,
            latestTimerChange: latestTimerChange,
            stoppedTitle: stoppedTitle,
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
        let categoryTitleByRootTaskID = try taskRepository.categoryAssignments()
            .categoryIDByRootTaskID.compactMapValues { categoryTitleByID[$0] }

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
            value: -TaskUsageRankingService.historyWindowDays,
            to: calendar.startOfDay(for: now)
        ) ?? now
        // A clock of another device may be ahead, so a running segment can
        // start after `now`, where the range does not reach.
        return try ledger.activeSegments()
            + ledger.segments(from: windowStart, to: now, now: now).filter { $0.endedAt != nil }
    }

    /// Lines on today's and tomorrow's diary pages (for the 24h hourly
    /// suggestion schedule).
    private func plannedLines(now: Date, calendar: Calendar) throws -> [PageLine] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        let dayKeys = [now, tomorrow].map { TaskRecurrenceDayKey.value(for: $0, timeZone: calendar.timeZone) }
        return try modelContext.fetch(FetchDescriptor<PageLine>(
            predicate: #Predicate { dayKeys.contains($0.dayKey) }
        ))
        .visibleDeduplicatedByID()
    }

    private func previousTimerSnapshot(
        in ledger: SwiftDataTimeTrackingRepository,
        catalog: TrackableTaskCatalog,
        activeTaskIDs: Set<UUID>,
        titleSnapshotBySessionID: [UUID: String],
        now: Date
    ) throws -> WidgetRecentTaskSnapshot? {
        guard let previous = try ledger.previousTrackableEndedSegment(
            before: now,
            excludingTaskIDs: activeTaskIDs,
            catalog: catalog
        ) else {
            return nil
        }
        let titleSnapshot: String? = if let cached = titleSnapshotBySessionID[previous.sessionID] {
            cached
        } else {
            try ledger.sessions(ids: [previous.sessionID]).first?.titleSnapshot
        }
        let display = TrackedTaskDisplay.resolve(
            taskID: previous.taskID,
            task: catalog.tree.taskByID[previous.taskID],
            parentPath: catalog.tree.taskParentPathByID[previous.taskID],
            titleSnapshot: titleSnapshot
        )
        return WidgetRecentTaskSnapshot(
            taskID: previous.taskID,
            title: SystemSurfaceLimits.title(display.title),
            path: SystemSurfaceLimits.path(display.path),
            colorHex: display.colorHex,
            iconName: display.iconName
        )
    }

    private func pinnedTaskIDs(preferences: [SyncedPreference]) -> [UUID] {
        let key = AppPreferenceKey.quickStartTaskIDs.rawValue
        guard let preference = preferences.logicalWinners(by: \.key)[key],
              preference.deletedAt == nil,
              let values = try? JSONDecoder().decode([String].self, from: Data(preference.valueJSON.utf8))
        else {
            return []
        }
        return values.compactMap(UUID.init(uuidString:))
    }
}
