import Foundation
import Testing
@testable import timetracker

struct TimelineChartLayoutTests {
    /// Records from one hour to another. One that starts when the last one
    /// ends must not look like a parallel timer.
    @Test(arguments: [
        ([9 ..< 11, 11 ..< 13, 13 ..< 15], [1, 1, 1]),
        ([9 ..< 11, 10 ..< 13, 13 ..< 15], [2, 2, 1]),
        // The last one is shorter than its symbol.
        ([1 ..< 3, 3 ..< 22, 22 ..< 23], [1, 1, 1]),
    ])
    func onlyRecordsAtTheSameTimeShareTheWidth(hours: [Range<Int>], laneCounts: [Int]) {
        let midnight = Date(timeIntervalSince1970: 1_699_920_000)
        func time(_ hour: Int) -> Date {
            midnight.addingTimeInterval(TimeInterval(hour) * 3600)
        }
        let entries = hours.map { hours in
            let interval = DateInterval(start: time(hours.lowerBound), end: time(hours.upperBound))
            return AnalyticsTimelineEntry(
                id: UUID(), taskID: UUID(), title: "", path: "",
                visual: TaskVisualPresentation(iconName: nil, colorHex: nil),
                recordEnd: interval.end, interval: interval, day: DateInterval(start: midnight, end: time(24))
            )
        }
        let bars = TimelineChartLayout.bars(
            entries: entries, compression: AnalyticsTimelineSnapshot(entries: entries).compression, axisLength: 340
        )
        let counts = TimelineChartLayout.sharedLaneCounts(bars.placementByID.values)
        #expect(entries.map { counts[$0.id] } == laneCounts)
        #expect(bars.placementByID[entries[2].id]?.lane == 0)
    }
}
