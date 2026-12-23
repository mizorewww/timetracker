import CoreGraphics
import Testing
@testable import timetracker

/// Charts must account for all of the time they are given.
@MainActor
struct ChartProjectionTests {
    private func item(_ id: String, _ seconds: Int) -> AnalyticsDistribution.Item {
        .init(id: id, title: id, subtitle: "", iconName: "clock", colorHex: "0A84FF", grossSeconds: seconds)
    }

    @Test
    func distributionGathersOverflowAndUnaccountedTimeInOther() {
        let distribution = AnalyticsDistribution(
            items: [item("a", 10), item("b", 40), item("c", 30), item("empty", 0)],
            reportedTotalSeconds: 100,
            maximumItemCount: 3,
            otherTitle: "Other"
        )

        #expect(distribution.items.map(\.title) == ["b", "c", "Other"])
        #expect(distribution.items.map(\.grossSeconds) == [40, 30, 30])
        #expect(distribution.totalSeconds == 100)
    }

    @Test
    func distributionShowsEveryItemThatFits() {
        let distribution = AnalyticsDistribution(
            items: [item("a", 10), item("b", 40)],
            reportedTotalSeconds: 0,
            maximumItemCount: 2,
            otherTitle: "Other"
        )

        #expect(distribution.items.map(\.id) == ["b", "a"])
        #expect(distribution.totalSeconds == 50)
    }

    @Test(arguments: [[1, 1000, 1], [5], [100, 100, 100, 100], [0, 7]], [0, 5000])
    func stackedBarFillsItsWidthAndKeepsSmallSegmentsVisible(values: [Int], total: Int) {
        let widths = StackedBarLayout.widths(values: values, total: total, availableWidth: 300, spacing: 3, minimumWidth: 4)

        #expect(abs(widths.reduce(0, +) + CGFloat(values.count - 1) * 3 - 300) < 0.01)
        #expect(widths.allSatisfy { $0 >= 3.99 })
    }

    @Test(arguments: [0, 1, 59, 3600, 3601, 50000, 86400, 400_000])
    func dailyAxisCoversTheLongestDayInFewSteps(maximumSeconds: Int) throws {
        let ticks = DailyTimeSeriesYAxisPolicy.tickSeconds(maximumSeconds: maximumSeconds)

        #expect(ticks.first == 0)
        #expect(try #require(ticks.last) >= maximumSeconds)
        #expect((2 ... 4).contains(ticks.count))
    }
}
