import CoreGraphics

nonisolated struct ActivityHeatmapLayoutPolicy: Equatable, Sendable {
    static let minimumCellSize: CGFloat = 12
    static let maximumCellSize: CGFloat = 24

    private static let dayCount: CGFloat = 7
    /// Beside and above the cells, for the weekday and month labels.
    static let horizontalAxisReserve: CGFloat = 34
    static let verticalAxisReserve: CGFloat = 27

    let availableWidth: CGFloat
    let weekCount: Int

    var cellSize: CGFloat {
        guard normalizedAvailableWidth > 0 else {
            return Self.minimumCellSize
        }

        for candidate in stride(
            from: Int(Self.maximumCellSize),
            through: Int(Self.minimumCellSize),
            by: -1
        ) {
            let size = CGFloat(candidate)
            if chartWidth(cellSize: size) <= normalizedAvailableWidth {
                return size
            }
        }
        return Self.minimumCellSize
    }

    var cellSpacing: CGFloat {
        Self.cellSpacing(for: cellSize)
    }

    var chartWidth: CGFloat {
        chartWidth(cellSize: cellSize)
    }

    var chartHeight: CGFloat {
        let rows = Self.dayCount
        return rows * cellSize
            + (rows - 1) * cellSpacing
            + Self.verticalAxisReserve
    }

    var overflowsAvailableWidth: Bool {
        guard normalizedAvailableWidth > 0 else { return false }
        return chartWidth > normalizedAvailableWidth + 0.5
    }

    private var normalizedAvailableWidth: CGFloat {
        guard availableWidth.isFinite, availableWidth > 0 else { return 0 }
        return availableWidth
    }

    private func chartWidth(cellSize: CGFloat) -> CGFloat {
        let columns = CGFloat(max(1, weekCount))
        return columns * cellSize
            + max(0, columns - 1) * Self.cellSpacing(for: cellSize)
            + Self.horizontalAxisReserve
    }

    private static func cellSpacing(for cellSize: CGFloat) -> CGFloat {
        switch cellSize {
        case ...13:
            2
        case ...19:
            3
        default:
            4
        }
    }
}
