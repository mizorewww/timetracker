import Foundation

nonisolated extension AnalyticsStore {
    func comparison(
        segments: [AnalyticsSegmentRecord],
        range: AnalyticsRange,
        currentInterval: DateInterval,
        evaluatedAt cutoff: Date,
        calendar: Calendar
    ) -> AnalyticsComparison {
        let window = comparisonWindow(
            for: range,
            currentInterval: currentInterval,
            evaluatedAt: cutoff,
            calendar: calendar
        )

        let current = totals(of: boundedSegments(segments, in: window.current, now: window.current.end))
        let previous = totals(of: boundedSegments(segments, in: window.previous, now: window.previous.end))
        return AnalyticsComparison(
            window: window,
            currentGrossSeconds: current.grossSeconds,
            previousGrossSeconds: previous.grossSeconds,
            currentWallSeconds: current.wallSeconds,
            previousWallSeconds: previous.wallSeconds
        )
    }
}
