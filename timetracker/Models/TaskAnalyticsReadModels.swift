import Foundation

nonisolated struct TaskAnalyticsPoint: Identifiable, Sendable {
    let taskID: UUID
    let title: String
    let path: String
    let colorHex: String?
    let iconName: String?
    let grossSeconds: Int
    let wallSeconds: Int

    var id: UUID {
        taskID
    }
}

nonisolated struct AnalyticsGroupBreakdownPoint: Identifiable, Sendable {
    enum GroupKind: String, Sendable {
        case rootTask
        case category
    }

    let id: String
    let kind: GroupKind
    let title: String
    let subtitle: String
    let iconName: String
    let colorHex: String
    let grossSeconds: Int
    let wallSeconds: Int
}

nonisolated struct TaskRecentRecordPoint: Identifiable {
    let id: UUID
    let taskID: UUID
    let title: String
    let path: String
    let startedAt: Date
    let endedAt: Date?
    let durationSeconds: Int
}

nonisolated struct TaskAnalyticsSnapshot {
    let taskID: UUID
    let range: AnalyticsRange
    let overview: AnalyticsOverview
    let comparison: AnalyticsComparison
    let rhythm: AnalyticsRhythm
    let quality: AnalyticsQuality
    let directSeconds: Int
    let descendantSeconds: Int
    let childBreakdown: [AnalyticsGroupBreakdownPoint]
    let daily: [DailyAnalyticsPoint]
    let recentRecords: [TaskRecentRecordPoint]
}

extension TaskRecentRecordPoint {
    func displayDurationSeconds(now: Date) -> Int {
        TrackedTimePolicy.elapsedSeconds(
            startedAt: startedAt,
            endedAt: endedAt,
            now: now
        )
    }
}
