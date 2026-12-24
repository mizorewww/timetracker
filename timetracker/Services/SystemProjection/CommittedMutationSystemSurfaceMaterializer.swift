import Foundation
import SwiftData

nonisolated enum CommittedMutationLiveActivityProjection:
    Equatable,
    Sendable
{
    case inactive
    case active(segmentID: String, LiveActivityTimer)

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
        let paths = paths(of: task, in: indexes)
        return .active(segmentID: segment.id.uuidString, LiveActivityTimer(
            taskTitle: SystemSurfaceLimits.title(task?.title ?? AppStrings.activeTimers),
            taskPath: SystemSurfaceLimits.path(paths.full),
            taskPathAbbreviated: SystemSurfaceLimits.path(paths.initials),
            iconName: visual.symbolName,
            colorHex: visual.colorHex,
            startedAt: segment.startedAt,
            endsAt: focusEndBySessionID[segment.sessionID]
        ))
    }

    /// A long way to a task loses its middle.
    private static func paths(of task: TaskNode?, in indexes: TaskTreeIndexes) -> (full: String, initials: String) {
        guard let task else {
            let text = AppStrings.localized("live.timer.defaultPath")
            return (text, text)
        }
        let parents = TaskTreeService.ancestorIDs(of: task.id, taskByID: indexes.taskByID)
            .reversed().compactMap { indexes.taskByID[$0]?.title }
        guard parents.isEmpty == false else { return (AppStrings.rootTask, AppStrings.rootTask) }
        var titles = parents + [task.title]
        if titles.count > 4 { titles.replaceSubrange(1 ..< titles.count - 2, with: ["…"]) }
        return (
            "/" + titles.joined(separator: "/"),
            "/" + titles.map { String($0.prefix(1)) }.joined(separator: "/")
        )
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
        let segments = try activitySegments(now: now, calendar: calendar)
        let sessionIDs = Array(Set(segments.map(\.sessionID)))
        let sessions = try modelContext
            .fetch(FetchDescriptor<TimeSession>(
                predicate: #Predicate { sessionIDs.contains($0.id) }
            ))
            .visibleDeduplicatedByID()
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
        let latestDailyTaskIDs = catalog.latestDailyTaskIDByEarlierID
        let quickStartTaskIDs = quickStartTaskIDs(
            preferences: preferences
        ).map { latestDailyTaskIDs[$0] ?? $0 }
        let availableTasks = catalog.trackableTasks.filter {
            latestDailyTaskIDs[$0.id] == nil || activeTaskIDs.contains($0.id)
        }
        let rankedTasks = TaskUsageRankingService.rankedTasks(
            availableTasks: availableTasks,
            activityByTaskID: activityByTaskID
        )
        let recentTasks = TaskUsageRankingService.frequentRecentTasks(
            availableTasks: availableTasks,
            rankedTasks: rankedTasks,
            activityByTaskID: activityByTaskID,
            excluding: activeTaskIDs,
            limit: SystemSurfaceLimits.maximumWidgetRecentTasks
        )
        let phases = try openPomodoroPhases()
        let focusEndBySessionID = Dictionary(
            phases.compactMap { phase in phase.run.sessionID.map { ($0, phase.end) } },
            uniquingKeysWith: min
        )
        let widgetSnapshot = WidgetSnapshotProjection.snapshot(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            taskByID: tree.taskByID,
            taskParentPathByID: tree.taskParentPathByID,
            recentTasks: recentTasks,
            generatedAt: now
        )
        let watchSnapshot = watchSnapshot(
            availableTasks: availableTasks,
            rankedTasks: rankedTasks,
            activityByTaskID: activityByTaskID,
            tree: tree,
            quickStartTaskIDs: quickStartTaskIDs,
            widgetSnapshot: widgetSnapshot
        )
        let liveActivity = CommittedMutationLiveActivityProjection.materialize(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            indexes: tree,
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

    /// The focuses and breaks that were not ended, also those whose time is up.
    private func openPomodoroPhases() throws -> [OpenPhase] {
        let candidateIDs = try modelContext
            .fetch(FetchDescriptor<PomodoroRun>(predicate: #Predicate { $0.endedAt == nil }))
            .map(\.id)
        // Re-read by ID, as below.
        return try modelContext
            .fetch(FetchDescriptor<PomodoroRun>(predicate: #Predicate { candidateIDs.contains($0.id) }))
            .visibleDeduplicatedByID()
            .compactMap { run in run.phaseDeadline.map { (run, $0) } }
    }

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
        now: Date,
        calendar: Calendar
    ) throws -> [TimeSegment] {
        let windowStart = calendar.date(
            byAdding: .day,
            value: -Self.activityWindowDays,
            to: calendar.startOfDay(for: now)
        ) ?? now
        let candidateIDs = try Array(Set(modelContext
                .fetch(FetchDescriptor<TimeSegment>(
                    predicate: #Predicate {
                        ($0.endedAt ?? now) > windowStart
                    }
                ))
                .map(\.id)))
        // Re-read by ID so last-writer-wins sees every duplicate row of a
        // candidate before tombstones are filtered.
        return try modelContext
            .fetch(FetchDescriptor<TimeSegment>(
                predicate: #Predicate { candidateIDs.contains($0.id) }
            ))
            .visibleDeduplicatedByID()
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

    private func watchSnapshot(
        availableTasks: [TaskNode],
        rankedTasks: [TaskNode],
        activityByTaskID: [UUID: TaskLedgerActivitySummary],
        tree: TaskTreeIndexes,
        quickStartTaskIDs: [UUID],
        widgetSnapshot: WidgetSnapshot
    ) -> WatchStateSnapshot {
        let availableTaskByID = Dictionary(
            availableTasks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let pinnedTasks = quickStartTaskIDs.compactMap {
            availableTaskByID[$0]
        }
        .deduplicatedByID()
        let fillTasks = TaskUsageRankingService.frequentRecentTasks(
            availableTasks: availableTasks,
            rankedTasks: rankedTasks,
            activityByTaskID: activityByTaskID,
            excluding: Set(pinnedTasks.map(\.id)),
            limit: SystemSurfaceLimits.maximumQuickStartTasks - pinnedTasks.count
        )
        return WatchStateProjectionService().snapshot(
            widgetSnapshot: widgetSnapshot,
            rankedTasks: rankedTasks,
            quickStartTasks: pinnedTasks + fillTasks,
            taskParentPathByID: tree.taskParentPathByID
        )
    }
}
