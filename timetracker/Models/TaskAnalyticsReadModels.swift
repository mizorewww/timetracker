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

nonisolated struct TaskAnalyticsSnapshot {
    let overview: AnalyticsOverview
    let rhythm: AnalyticsRhythm
    let quality: AnalyticsQuality
    let directSeconds: Int
    let descendantSeconds: Int
    let childBreakdown: [AnalyticsGroupBreakdownPoint]
}
