import Foundation
import Testing
@testable import timetracker

struct TimelineLayoutTests {
    private let midnight = Date(timeIntervalSince1970: 1_699_920_000)

    /// Records from one second of the day to another.
    private func layout(_ records: [Range<Int>]) -> TimelineLayout {
        func time(_ second: Int) -> Date {
            midnight.addingTimeInterval(TimeInterval(second))
        }
        let entries = records.map { record in
            let interval = DateInterval(start: time(record.lowerBound), end: time(record.upperBound))
            return AnalyticsTimelineEntry(
                id: UUID(), taskID: UUID(), title: "", visual: TaskVisualPresentation(iconName: nil, colorHex: nil),
                recordEnd: interval.end, interval: interval, day: DateInterval(start: midnight, end: time(86400))
            )
        }
        return TimelineLayout(entries: entries, minimumBar: 24, breakExtent: 30)
    }

    /// One that starts when the last one ends must not look like a parallel
    /// timer, however short they are.
    @Test(arguments: [
        ([0 ..< 7200, 7200 ..< 14400, 14400 ..< 21600], [1, 1, 1]),
        ([0 ..< 7200, 3600 ..< 14400, 14400 ..< 21600], [2, 2, 1]),
        ([0 ..< 7200, 7200 ..< 7203, 7203 ..< 7204, 7210 ..< 7222], [1, 1, 1, 1]),
    ])
    func onlyRecordsAtTheSameTimeShareTheWidth(records: [Range<Int>], laneCounts: [Int]) {
        #expect(layout(records).bars.map(\.laneCount) == laneCounts)
    }

    @Test
    func everyRecordCanBeReadAndCoversNoOther() throws {
        let timeline = layout([
            0 ..< 7200, 60 ..< 61, 61 ..< 70, 3600 ..< 3605, 7200 ..< 7201, 7201 ..< 7300, 30000 ..< 30001,
        ])
        for (index, bar) in timeline.bars.enumerated() {
            #expect(bar.span.upperBound - bar.span.lowerBound > 23.99)
            for other in timeline.bars.dropFirst(index + 1) where other.lane == bar.lane {
                #expect(other.span.lowerBound > bar.span.upperBound - 0.01)
            }
        }
        #expect(timeline.breaks.count == 1)
        let pause = try #require(timeline.breaks.first)
        #expect(abs(pause.span.upperBound - pause.span.lowerBound - 30) < 0.01)
    }

    @Test(arguments: [0 ..< 60, 0 ..< 3000, 1800 ..< 9000, 0 ..< 40000])
    func timesKeepTheirDistance(record: Range<Int>) {
        let positions = layout([record]).ticks(spacing: 32).map(\.position)
        #expect(positions.isEmpty == false)
        #expect(zip(positions, positions.dropFirst()).allSatisfy { $1 - $0 >= 32 })
    }

    @Test
    func theTimeAfterALongBreakIsShown() {
        let ticks = layout([0 ..< 9000, 30600 ..< 32000, 32000 ..< 45000]).ticks(spacing: 32)
        #expect(ticks.contains { $0.date == midnight.addingTimeInterval(30600) })
        #expect(zip(ticks, ticks.dropFirst()).allSatisfy { $1.position - $0.position >= 32 })
    }
}
