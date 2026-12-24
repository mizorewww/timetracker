import Foundation

nonisolated struct AnalyticsPeakHour {
    let hour: Int
    let seconds: Int
}

nonisolated enum AnalyticsSelectionPolicy {
    static func rankedTasks(_ points: [TaskAnalyticsPoint]) -> [TaskAnalyticsPoint] {
        points.sorted { lhs, rhs in
            if lhs.grossSeconds != rhs.grossSeconds {
                return lhs.grossSeconds > rhs.grossSeconds
            }
            if lhs.wallSeconds != rhs.wallSeconds {
                return lhs.wallSeconds > rhs.wallSeconds
            }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.taskID < rhs.taskID
        }
    }

    /// Selects the earliest local hour when multiple buckets share the peak.
    static func peakHour(in hourlySeconds: [Int: Int]) -> AnalyticsPeakHour? {
        hourlySeconds.reduce(nil) { best, candidate in
            let next = AnalyticsPeakHour(hour: candidate.key, seconds: candidate.value)
            guard let best else { return next }
            if next.seconds != best.seconds {
                return next.seconds > best.seconds ? next : best
            }
            return next.hour < best.hour ? next : best
        }
    }
}
