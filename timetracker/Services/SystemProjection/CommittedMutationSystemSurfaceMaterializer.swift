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
        titleSnapshotBySessionID: [UUID: String] = [:],
        previousTaskTitle: String? = nil,
        now: Date
    ) -> Self {
        let running = activeSegments.filter { $0.startedAt <= now }
        guard let segment = running.first else { return .inactive }
        let display = TrackedTaskDisplay.resolve(
            taskID: segment.taskID,
            task: indexes.taskByID[segment.taskID],
            parentPath: indexes.taskParentPathByID[segment.taskID],
            titleSnapshot: titleSnapshotBySessionID[segment.sessionID]
        )
        return .active(LiveActivityTimer(
            segmentID: segment.id,
            taskTitle: SystemSurfaceLimits.title(display.title),
            taskPath: SystemSurfaceLimits.path(display.path),
            iconName: display.visual.symbolName,
            colorHex: display.visual.colorHex,
            startedAt: segment.startedAt,
            endsAt: focusEndBySessionID[segment.sessionID],
            previousTaskTitle: previousTaskTitle.map(SystemSurfaceLimits.title),
            latestActiveStartedAt: running.last?.startedAt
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
}

/// Reads one fresh generation of committed SwiftData facts on its dedicated
/// model executor, then materializes the immutable Widget, Watch, and Live
/// Activity values on that same executor.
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
        let activeSegments = readableSegments.filter { $0.endedAt == nil }
        let activeTaskIDs = Set(activeSegments.map(\.taskID))
        let latestDailyTaskIDs = catalog.latestDailyTaskIDByEarlierID
        let quickStartTaskIDs = quickStartTaskIDs(
            preferences: preferences
        ).map { latestDailyTaskIDs[$0] ?? $0 }
        let availableTasks = catalog.trackableTasks.filter {
            latestDailyTaskIDs[$0.id] == nil || activeTaskIDs.contains($0.id)
        }
        let availableTaskByID = availableTasks.latestByID()
        let candidates = availableTasks.map { RankingCandidateTask(id: $0.id, updatedAt: $0.updatedAt) }
        let starts = readableSegments.map { segment in
            RankingStartEvent(
                taskID: latestDailyTaskIDs[segment.taskID] ?? segment.taskID,
                startedAt: segment.startedAt
            )
        }
        let planned = try plannedTasks(
            now: now,
            calendar: calendar,
            taskByID: tree.taskByID,
            latestDailyTaskIDs: latestDailyTaskIDs
        )

        let suggestions = TaskUsageRankingService.hourlySuggestions(
            candidates: candidates,
            starts: starts,
            planned: planned,
            pinnedTaskIDs: quickStartTaskIDs,
            excluding: activeTaskIDs,
            now: now,
            hours: 24,
            limit: 8,
            calendar: calendar
        )
        let rankedTaskIDs = TaskUsageRankingService.rank(
            candidates: candidates,
            starts: starts,
            planned: planned,
            pinnedTaskIDs: [],
            excluding: [],
            now: now,
            calendar: calendar,
            limit: nil,
            fallbackLimit: nil
        )
        let quickStartRankedIDs = TaskUsageRankingService.rank(
            candidates: candidates,
            starts: starts,
            planned: planned,
            pinnedTaskIDs: quickStartTaskIDs,
            excluding: [],
            now: now,
            calendar: calendar,
            limit: SystemSurfaceLimits.maximumQuickStartTasks
        )
        let rankedTasks = rankedTaskIDs.compactMap { availableTaskByID[$0] }
        let quickStartTasks = quickStartRankedIDs.compactMap { availableTaskByID[$0] }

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
        let widgetSnapshot = WidgetSnapshotProjection.snapshot(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            taskByID: tree.taskByID,
            taskParentPathByID: tree.taskParentPathByID,
            titleSnapshotBySessionID: titleSnapshotBySessionID,
            recentTasks: widgetSuggestedTasks,
            suggestions: suggestions,
            previousTimer: previousTimer,
            generatedAt: now
        )
        let watchSnapshot = WatchStateProjectionService().snapshot(
            widgetSnapshot: widgetSnapshot,
            rankedTasks: rankedTasks,
            quickStartTasks: quickStartTasks,
            suggestions: suggestions,
            taskParentPathByID: tree.taskParentPathByID
        )
        let liveActivity = CommittedMutationLiveActivityProjection.materialize(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            indexes: tree,
            titleSnapshotBySessionID: titleSnapshotBySessionID,
            previousTaskTitle: previousTimer?.title,
            now: now
        )
        return CommittedMutationSystemProjectionMaterialization(
            widgetSnapshot: widgetSnapshot,
            watchSnapshot: watchSnapshot,
            liveActivity: liveActivity,
            phaseEnd: phaseEnd(phases, tree: tree, now: now)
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

    /// Incomplete task lines on today's and tomorrow's diary pages (for the 24h
    /// hourly suggestion schedule).
    private func plannedTasks(
        now: Date,
        calendar: Calendar,
        taskByID: [UUID: TaskNode],
        latestDailyTaskIDs: [UUID: UUID]
    ) throws -> [RankingPlannedTask] {
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86400)
        let tomorrowKey = TaskRecurrenceDayKey.value(for: tomorrow, timeZone: calendar.timeZone)
        let dayKeys = [todayKey, tomorrowKey]
        let lines = try modelContext.fetch(FetchDescriptor<PageLine>(
            predicate: #Predicate { dayKeys.contains($0.dayKey) }
        ))
        .visibleDeduplicatedByID()
        return lines.compactMap { line in
            guard line.kind == .task,
                  let taskID = line.taskID,
                  taskByID[taskID] != nil,
                  line.isCompleted(taskByID: taskByID) == false
            else {
                return nil
            }
            return RankingPlannedTask(
                taskID: latestDailyTaskIDs[taskID] ?? taskID,
                dayKey: line.dayKey,
                startsAt: line.startsAt,
                minutes: line.minutes
            )
        }
    }

    private func previousTimerSnapshot(
        in ledger: SwiftDataTimeTrackingRepository,
        catalog: TrackableTaskCatalog,
        activeTaskIDs: Set<UUID>,
        titleSnapshotBySessionID: [UUID: String],
        now: Date
    ) throws -> WidgetRecentTaskSnapshot? {
        let trackableIDs = Set(catalog.trackableTasks.map(\.id))
        guard let previous = try ledger.latestReadableEndedSegment(before: now, inclusive: true, matching: { segment in
            activeTaskIDs.contains(segment.taskID) == false
                && (segment.taskID == TimeSession.unassignedTaskID || trackableIDs.contains(segment.taskID))
        }) else {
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
