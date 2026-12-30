import Foundation

/// Builds the Watch state from already loaded facts.
nonisolated struct WatchStateProjectionService {
    private static let maximumRecentEndedSegments = 12

    func snapshot(
        widgetSnapshot: WidgetSnapshot,
        rankedTasks: [TaskNode],
        suggestions: [SystemSurfaceSuggestionSlot],
        taskByID: [UUID: TaskNode],
        taskParentPathByID: [UUID: String],
        readableSegments: [TimeSegment],
        sessions: [TimeSession],
        trackableTaskIDs: Set<UUID>,
        processedCommandIDs: [UUID]
    ) -> WatchStateSnapshot {
        let activeTimers = widgetSnapshot.activeTimers.running

        // Running tasks fit even when there are too many.
        let activeTaskIDs = Set(activeTimers.map(\.taskID))
        let tasks = rankedTasks.filter { activeTaskIDs.contains($0.id) }
            + rankedTasks.filter { activeTaskIDs.contains($0.id) == false }

        let recentEndedSegments = endedSegmentSnapshots(
            activeTimers: activeTimers,
            readableSegments: readableSegments,
            sessions: sessions,
            taskByID: taskByID,
            taskParentPathByID: taskParentPathByID,
            trackableTaskIDs: trackableTaskIDs
        )

        return WatchStateSnapshot(
            generatedAt: widgetSnapshot.generatedAt,
            activeTimers: activeTimers,
            recentEndedSegments: recentEndedSegments,
            suggestions: suggestions,
            recentTasks: tasks.prefix(SystemSurfaceLimits.maximumWatchTasks).map {
                WatchRecentTaskSnapshot(task: $0, parentPath: taskParentPathByID[$0.id])
            },
            processedCommandIDs: processedCommandIDs
        )
    }

    private func endedSegmentSnapshots(
        activeTimers: [WatchActiveTimerSnapshot],
        readableSegments: [TimeSegment],
        sessions: [TimeSession],
        taskByID: [UUID: TaskNode],
        taskParentPathByID: [UUID: String],
        trackableTaskIDs: Set<UUID>
    ) -> [WatchEndedSegmentSnapshot] {
        let sessionsByID = sessions.latestByID()
        let segmentCountBySessionID = readableSegments.reduce(into: [UUID: Int]()) { counts, segment in
            counts[segment.sessionID, default: 0] += 1
        }
        let sortedEnded = readableSegments
            .filter { $0.endedAt != nil }
            .sorted { lhs, rhs in
                let lhsEnd = lhs.endedAt ?? .distantPast
                let rhsEnd = rhs.endedAt ?? .distantPast
                if lhsEnd != rhsEnd { return lhsEnd > rhsEnd }
                return DatedIdentityOrder.newestFirst(lhs.startOrderKey, rhs.startOrderKey)
            }

        var chosenByID: [UUID: TimeSegment] = [:]
        for active in activeTimers {
            let abutting = sortedEnded.filter { $0.endedAt == active.startedAt }
            if abutting.isEmpty {
                if let previous = sortedEnded.first(where: { ($0.endedAt ?? .distantFuture) < active.startedAt }) {
                    chosenByID[previous.id] = previous
                }
            } else {
                for segment in abutting {
                    chosenByID[segment.id] = segment
                }
            }
        }
        for segment in sortedEnded.prefix(Self.maximumRecentEndedSegments) {
            chosenByID[segment.id] = segment
        }

        return sortedEnded.compactMap { segment in
            guard chosenByID[segment.id] != nil, let endedAt = segment.endedAt else { return nil }
            let session = sessionsByID[segment.sessionID]
            let display = TrackedTaskDisplay.resolve(
                taskID: segment.taskID,
                task: taskByID[segment.taskID],
                parentPath: taskParentPathByID[segment.taskID],
                titleSnapshot: session?.titleSnapshot
            )
            return WatchEndedSegmentSnapshot(
                id: segment.id,
                taskID: segment.taskID,
                title: SystemSurfaceLimits.title(display.title),
                path: SystemSurfaceLimits.path(display.path),
                startedAt: segment.startedAt,
                endedAt: endedAt,
                colorHex: display.colorHex,
                iconName: display.iconName,
                note: session?.note,
                isManual: segment.source == .manual,
                canContinue: TimerRapidRestartPolicy.supportsCoalescing(segment.source)
                    && segmentCountBySessionID[segment.sessionID] == 1,
                isTrackable: segment.taskID == TimeSession.unassignedTaskID
                    || trackableTaskIDs.contains(segment.taskID)
            )
        }
    }
}
