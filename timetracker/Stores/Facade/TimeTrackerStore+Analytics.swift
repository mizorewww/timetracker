import Foundation

extension TimeTrackerStore {
    func completedFocusRoundSegments(
        segmentIDs: [UUID]
    ) -> [TimeSegment] {
        segmentIDs.compactMap { segmentID in
            guard let segment = ledgerDomainStore.segment(for: segmentID),
                  segment.deletedAt == nil
            else {
                return nil
            }
            return segment
        }
    }

    func cachedAnalyticsSnapshot(
        for range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation,
        calendar: Calendar = .current
    ) -> AnalyticsSnapshot? {
        analyticsDomainStore.cachedSnapshot(
            for: range,
            evaluationKey: AnalyticsEvaluationCacheKey(
                evaluation: evaluation,
                liveRefreshBucket: analyticsLiveRefreshBucket(for: evaluation),
                calendar: calendar
            )
        )
    }

    func taskAnalyticsSnapshot(
        for request: TaskAnalyticsSnapshotRequest,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskAnalyticsSnapshot? {
        guard let task = task(for: request.taskID) else { return nil }
        if let snapshot = analyticsDomainStore.taskSnapshots[request] { return snapshot }

        let interval = request.evaluationKey.interval
        let snapshot = analyticsDomainStore.taskSnapshot(
            task: analyticsRecord(of: task),
            tasks: tasks.map(analyticsRecord),
            segments: visibleSegments(overlapping: interval, taskIDs: request.taskIDs, now: now).map(analyticsRecord),
            interval: interval,
            now: now,
            calendar: calendar,
            dayText: { taskRecurrenceOccurrence(ofGeneratedTask: $0)?.formattedDateText() }
        )
        analyticsDomainStore.cache(snapshot, for: request)
        return snapshot
    }

    /// The task under the parent the task tree shows it with.
    func analyticsRecord(of task: TaskNode) -> AnalyticsTaskRecord {
        AnalyticsTaskRecord(
            task,
            parentID: taskTreeIndexes.taskIDsToDisplayAsRoots.contains(task.id) ? nil : task.parentID
        )
    }

    func analyticsRecord(of segment: TimeSegment) -> AnalyticsSegmentRecord {
        AnalyticsSegmentRecord(
            segment,
            dailyTaskID: todayHeatmapRecurrenceProjection.ownerTaskID(for: segment.taskID)
        )
    }

    func taskAnalyticsSnapshotRequest(
        for task: TaskNode,
        range: AnalyticsRange,
        referenceDate: Date,
        liveNow: Date,
        calendar: Calendar = .current
    ) -> TaskAnalyticsSnapshotRequest {
        let taskIDs = taskAndDescendantIDs(for: task.id)
        let evaluation = range.evaluation(
            referenceDate: referenceDate,
            liveNow: liveNow,
            calendar: calendar
        )
        return TaskAnalyticsSnapshotRequest(
            taskID: task.id,
            taskIDs: taskIDs,
            range: range,
            evaluation: evaluation,
            revision: analyticsRevision,
            liveRefreshBucket: analyticsLiveRefreshBucket(
                for: evaluation,
                taskIDs: taskIDs
            ),
            calendar: calendar
        )
    }

    func analyticsLiveRefreshBucket(
        for evaluation: AnalyticsPeriodEvaluation,
        taskIDs: Set<UUID>? = nil
    ) -> Int? {
        guard evaluation.interval.contains(evaluation.clockReference) else { return nil }
        let hasOverlappingActiveSegment = activeSegments.contains { segment in
            guard segment.deletedAt == nil,
                  taskIDs?.contains(segment.taskID) ?? true else { return false }
            return TrackedTimePolicy.overlaps(
                startedAt: segment.startedAt,
                endedAt: segment.endedAt,
                interval: evaluation.interval,
                now: evaluation.cutoff
            )
        }
        // Without a timer only "the same time last period" moves on, for which
        // a quarter of an hour is close enough.
        let bucketSeconds: TimeInterval = hasOverlappingActiveSegment ? 60 : 15 * 60
        return Int(evaluation.clockReference.timeIntervalSinceReferenceDate / bucketSeconds)
    }

    func analyticsSegments(
        for range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation,
        calendar: Calendar
    ) -> [TimeSegment] {
        let current = evaluation.interval
        let previous = analyticsDomainStore.previousDecisionInterval(
            for: range,
            currentInterval: current,
            calendar: calendar
        )
        let interval = DateInterval(start: previous.start, end: current.end)
        return visibleSegments(
            overlapping: interval,
            now: evaluation.cutoff
        )
    }
}
