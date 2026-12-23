import Foundation

/// The records of one day in order.
nonisolated struct AnalyticsTimelineSnapshot: Equatable, Sendable {
    let entries: [AnalyticsTimelineEntry]
    let compression: TimelineAxisCompression

    static let empty = AnalyticsTimelineSnapshot(entries: [])

    init(entries: [AnalyticsTimelineEntry]) {
        self.entries = entries.sorted {
            ($0.startedAt, $0.endedAt, $0.id.uuidString) < ($1.startedAt, $1.endedAt, $1.id.uuidString)
        }
        let start = entries.map(\.startedAt).min() ?? .distantPast
        let end = entries.map(\.endedAt).max() ?? start.addingTimeInterval(1)
        compression = TimelineAxisCompression(
            displayInterval: DateInterval(start: start, end: end), busyIntervals: entries.map(\.interval)
        )
    }

    var displayInterval: DateInterval {
        compression.displayInterval
    }
}

nonisolated struct AnalyticsTimelineEntry: Identifiable, Equatable, Sendable {
    /// The record's ID.
    let id: UUID
    let taskID: UUID
    let title: String
    let path: String
    let visual: TaskVisualPresentation
    /// The record still runs, so its end is now. On an earlier day it is midnight.
    let isRunning: Bool
    /// The part of the record inside the day.
    let interval: DateInterval

    init(
        id: UUID,
        taskID: UUID,
        title: String,
        path: String,
        visual: TaskVisualPresentation,
        recordEnd: Date?,
        interval: DateInterval,
        day: DateInterval
    ) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.path = path
        self.visual = visual
        isRunning = interval.end < day.end && (recordEnd ?? .distantFuture) > interval.end
        self.interval = interval
    }

    var startedAt: Date {
        interval.start
    }

    var endedAt: Date {
        interval.end
    }

    var durationSeconds: Int {
        Int(interval.duration)
    }

    var timeRange: String {
        let end = isRunning ? AppStrings.localized("common.now") : TimeDisplayFormatter.hourMinute(endedAt)
        return "\(TimeDisplayFormatter.hourMinute(startedAt)) - \(end)"
    }
}
