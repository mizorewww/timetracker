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
        now: Date
    ) -> Self {
        guard let segment = activeSegments.first(where: { $0.startedAt <= now }) else { return .inactive }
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
        let availableTaskByID = availableTasks.latestByID()
        let pinnedTasks = quickStartTaskIDs.compactMap { availableTaskByID[$0] }.deduplicatedByID()
        let quickStartTasks = pinnedTasks + TaskUsageRankingService.frequentRecentTasks(
            availableTasks: availableTasks,
            rankedTasks: rankedTasks,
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
        let titleSnapshotBySessionID = sessions.reduce(into: [UUID: String]()) { result, session in
            if let title = session.titleSnapshot, title.isEmpty == false {
                result[session.id] = title
            }
        }
        let widgetSnapshot = WidgetSnapshotProjection.snapshot(
            activeSegments: activeSegments,
            focusEndBySessionID: focusEndBySessionID,
            taskByID: tree.taskByID,
            taskParentPathByID: tree.taskParentPathByID,
            titleSnapshotBySessionID: titleSnapshotBySessionID,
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
            titleSnapshotBySessionID: titleSnapshotBySessionID,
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
