import Foundation

nonisolated extension AnalyticsStore {
    /// The stretches in which several records ran at once, most double-counted
    /// time first.
    func overlapSegments(
        items: [AnalyticsBoundedSegment],
        input: AnalyticsSnapshotInput
    ) -> [OverlapAnalyticsPoint] {
        overlapWindows(items: items).map { window in
            let participants = window.taskIDs.map { taskID in
                OverlapAnalyticsParticipant(id: taskID, title: input.title(ofTask: taskID))
            }
            return OverlapAnalyticsPoint(
                start: window.start,
                end: window.end,
                concurrentSegmentCount: window.count,
                participantCount: participants.count,
                visibleParticipants: Array(participants.sorted().prefix(3)),
                excessDurationSeconds: DateInterval(start: window.start, end: window.end).wholeSeconds * (window.count - 1)
            )
        }
        .sorted {
            $0.excessDurationSeconds != $1.excessDurationSeconds
                ? $0.excessDurationSeconds > $1.excessDurationSeconds
                : $0.start < $1.start
        }
    }

    private func overlapWindows(
        items: [AnalyticsBoundedSegment]
    ) -> [(start: Date, end: Date, count: Int, taskIDs: Set<UUID>)] {
        let changes = items.flatMap { item in
            [(date: item.interval.start, taskID: item.segment.dailyTaskID, step: 1),
             (date: item.interval.end, taskID: item.segment.dailyTaskID, step: -1)]
        }
        .sorted { $0.date < $1.date }
        var windows: [(start: Date, end: Date, count: Int, taskIDs: Set<UUID>)] = []
        var running: [UUID: Int] = [:]
        var start = Date.distantPast
        for change in changes {
            let count = running.values.reduce(0, +)
            if change.date > start, count > 1 {
                let taskIDs = Set(running.keys)
                if let last = windows.last, last.end == start, last.count == count, last.taskIDs == taskIDs {
                    windows[windows.count - 1].end = change.date
                } else {
                    windows.append((start, change.date, count, taskIDs))
                }
            }
            start = change.date
            let remaining = running[change.taskID, default: 0] + change.step
            running[change.taskID] = remaining == 0 ? nil : remaining
        }
        return windows
    }
}
