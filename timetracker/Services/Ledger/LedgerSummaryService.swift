import Foundation

nonisolated enum LedgerSummaryService {
    static func totalSeconds(
        taskIDs: Set<UUID>,
        segments: [TimeSegment],
        mode: AggregationMode = .gross,
        now: Date = Date()
    ) -> Int {
        let filtered = segments
            .visibleDeduplicatedByID()
            .filter { taskIDs.contains($0.taskID) }
        return TimeAggregationService.totalSeconds(segments: filtered, mode: mode, now: now)
    }
}
