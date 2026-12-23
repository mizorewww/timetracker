import Foundation

nonisolated extension AnalyticsStore {
    func comparison(
        segments: [AnalyticsSegmentRecord],
        range: AnalyticsRange,
        currentInterval: DateInterval,
        evaluatedAt cutoff: Date,
        calendar: Calendar
    ) -> AnalyticsComparison {
        guard let window = comparisonWindow(
            for: range,
            currentInterval: currentInterval,
            evaluatedAt: cutoff,
            calendar: calendar
        ) else {
            return emptyComparison(at: cutoff)
        }

        let current = overview(items: boundedSegments(segments, in: window.current, now: window.current.end))
        let previous = overview(items: boundedSegments(segments, in: window.previous, now: window.previous.end))
        return AnalyticsComparison(
            window: window,
            currentGrossSeconds: current.grossSeconds,
            previousGrossSeconds: previous.grossSeconds,
            currentWallSeconds: current.wallSeconds,
            previousWallSeconds: previous.wallSeconds
        )
    }

    private func emptyComparison(at date: Date) -> AnalyticsComparison {
        let emptyWindow = DateInterval(start: date, duration: 0)
        return AnalyticsComparison(
            window: AnalyticsComparisonWindow(
                current: emptyWindow,
                previous: emptyWindow,
                basis: .matchedProgress
            ),
            currentGrossSeconds: 0,
            previousGrossSeconds: 0,
            currentWallSeconds: 0,
            previousWallSeconds: 0
        )
    }
}
