import CoreGraphics

enum DailyTimeSeriesChartMode {
    case grossBars
    case grossAndWallBars
    case wallBarsAndGrossLine
}

nonisolated enum DailyTimeSeriesXAxisPolicy {
    static func labelIndices(
        pointCount: Int,
        maximumLabelCount: Int
    ) -> [Int] {
        guard pointCount > 0, maximumLabelCount > 0 else { return [] }
        let labelCount = min(pointCount, maximumLabelCount)
        guard labelCount > 1 else { return [0] }

        return (0 ..< labelCount).map { position in
            position * (pointCount - 1) / (labelCount - 1)
        }
    }
}

nonisolated enum DailyTimeSeriesYAxisPolicy {
    private static let steps = [
        10, 20, 30, 60, 120, 300, 600, 900, 1200, 1800,
        3600, 7200, 10800, 14400, 21600, 28800, 43200,
    ]

    /// Grid values from zero up to at least `maximumSeconds`, at most three
    /// round time steps apart.
    static func tickSeconds(maximumSeconds: Int) -> [Int] {
        let day = 86400
        let step = steps.first { $0 * 3 >= maximumSeconds }
            ?? (maximumSeconds + 3 * day - 1) / (3 * day) * day
        let count = max(1, (maximumSeconds + step - 1) / step)
        return (0 ... count).map { $0 * step }
    }
}

nonisolated struct DailyTimeSeriesChartLayoutPolicy: Equatable {
    static let roomyWidth: CGFloat = 520
    let availableWidth: CGFloat

    var isCompact: Bool {
        availableWidth < Self.roomyWidth
    }

    var trailingAxisClearance: CGFloat {
        isCompact ? 8 : 48
    }

    var maximumLabelCount: Int {
        isCompact ? 5 : 8
    }
}
