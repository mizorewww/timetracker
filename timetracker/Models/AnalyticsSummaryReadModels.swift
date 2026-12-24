import Foundation

nonisolated struct TrackedTimeTotals: Sendable {
    let grossSeconds: Int
    /// Counts time with several timers once.
    let wallSeconds: Int

    var overlapSeconds: Int {
        grossSeconds - wallSeconds
    }
}

nonisolated struct AnalyticsOverview: Sendable {
    let grossSeconds: Int
    let wallSeconds: Int
    let pomodoroCount: Int

    /// The difference of the two as they are shown, in whole minutes, unless
    /// seconds are shown.
    var overlapSeconds: Int {
        let difference = grossSeconds - wallSeconds
        return min(difference, wallSeconds) < 60 ? difference : (grossSeconds / 60 - wallSeconds / 60) * 60
    }
}

nonisolated struct AnalyticsComparison: Sendable {
    let window: AnalyticsComparisonWindow
    let currentGrossSeconds: Int
    let previousGrossSeconds: Int
    let currentWallSeconds: Int
    let previousWallSeconds: Int

    var grossDeltaSeconds: Int {
        currentGrossSeconds - previousGrossSeconds
    }

    var wallDeltaSeconds: Int {
        currentWallSeconds - previousWallSeconds
    }
}

nonisolated struct AnalyticsRhythm: Sendable {
    let activeDayCount: Int
    let dailyAverageGrossSeconds: Int
    let peakHour: Int?
    let peakHourSeconds: Int
    let longestContinuousSeconds: Int
    let averageSegmentSeconds: Int
    let segmentCount: Int
}

nonisolated struct AnalyticsQuality: Sendable {
    let overlapRatio: Double
    let switchCount: Int
    let shortSegmentCount: Int
    let shortSegmentRatio: Double
}

nonisolated struct AnalyticsInsight: Identifiable, Sendable {
    enum Severity: String, Sendable {
        case neutral
        case warning
        case critical
    }

    let id: String
    let title: String
    let value: String
    let body: String
    let severity: Severity
    let taskID: UUID?
}

nonisolated struct DailyAnalyticsPoint: Identifiable, Equatable, Sendable {
    let date: Date
    let grossSeconds: Int
    let wallSeconds: Int
    let label: String

    var id: Date {
        date
    }
}

nonisolated struct HourTaskActivity: Identifiable, Equatable, Sendable {
    let hour: Int
    let slices: [HourTaskSlice]

    var id: Int {
        hour
    }

    var totalSeconds: Int {
        slices.reduce(0) { $0 + $1.seconds }
    }
}

nonisolated struct HourTaskSlice: Identifiable, Equatable, Sendable {
    let taskID: UUID
    let title: String
    let colorHex: String
    let seconds: Int

    var id: UUID {
        taskID
    }
}
