import Foundation

nonisolated extension AnalyticsStore {
    func overlapSegments(
        items: [AnalyticsBoundedSegment],
        tasks: [AnalyticsTaskRecord],
        sessions: [AnalyticsSessionRecord]
    ) -> [OverlapAnalyticsPoint] {
        guard items.count > 1 else { return [] }

        let participantsByTaskID = overlapParticipants(
            taskIDs: Set(items.map(\.segment.dailyTaskID)),
            tasks: tasks,
            sessions: sessions
        )
        return OverlapWindowSweepEngine.overlapPoints(
            segments: items.map {
                OverlapSweepSegment(
                    id: $0.segment.id,
                    taskID: $0.segment.dailyTaskID,
                    interval: $0.interval
                )
            },
            participantsByTaskID: participantsByTaskID,
            expectedExcessSeconds: overview(items: items).overlapSeconds
        )
    }

    func overlapParticipants(
        taskIDs: Set<UUID>,
        tasks: [AnalyticsTaskRecord],
        sessions: [AnalyticsSessionRecord]
    ) -> [UUID: OverlapAnalyticsParticipant] {
        let taskByID = tasks.latestByID()
        let fallbackTitleByTaskID = AnalyticsSelectionPolicy.latestSessionTitleByTaskID(
            sessions: sessions,
            restrictingTo: taskIDs
        )

        return taskIDs.reduce(into: [UUID: OverlapAnalyticsParticipant]()) { result, taskID in
            let title = taskByID[taskID]?.title
                ?? fallbackTitleByTaskID[taskID]
                ?? AppStrings.localized("task.unavailable")
            result[taskID] = OverlapAnalyticsParticipant(id: taskID, title: title)
        }
    }
}
