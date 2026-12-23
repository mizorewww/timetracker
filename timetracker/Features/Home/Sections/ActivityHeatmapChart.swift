import Charts
import SwiftUI

struct ActivityHeatmapChart: View {
    let snapshot: TaskActivityHeatmapSnapshot
    let availableWidth: CGFloat

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Cells warm up from empty the first time the chart appears.
    @State private var isRevealed = false

    private let cells: [ActivityHeatmapChartCell]

    init(
        snapshot: TaskActivityHeatmapSnapshot,
        availableWidth: CGFloat
    ) {
        self.snapshot = snapshot
        self.availableWidth = availableWidth
        cells = snapshot.weeks.enumerated().flatMap { weekIndex, week in
            week.days.enumerated().map { weekdayIndex, day in
                ActivityHeatmapChartCell(
                    day: day,
                    weekPosition: Double(weekIndex),
                    weekdayPosition: Double(6 - weekdayIndex)
                )
            }
        }
    }

    var body: some View {
        Chart(cells) { cell in
            RectangleMark(
                x: .value(
                    AppStrings.localized("home.heatmap.chart.week"),
                    cell.weekPosition
                ),
                y: .value(
                    AppStrings.localized("home.heatmap.chart.weekday"),
                    cell.weekdayPosition
                ),
                width: .fixed(layoutPolicy.cellSize),
                height: .fixed(layoutPolicy.cellSize)
            )
            .foregroundStyle(fillColor(for: cell.day))
            .cornerRadius(2)
            .annotation(position: .overlay) {
                if cell.day.isToday {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .stroke(.primary.opacity(0.72), lineWidth: 1)
                        .frame(
                            width: layoutPolicy.cellSize,
                            height: layoutPolicy.cellSize
                        )
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(
            domain: -0.5 ... max(0.5, Double(snapshot.weeks.count) - 0.5),
            range: .plotDimension(startPadding: 1, endPadding: 1)
        )
        .chartYScale(
            domain: -0.5 ... 6.5,
            range: .plotDimension(startPadding: 1, endPadding: 1)
        )
        .chartXAxis {
            AxisMarks(
                position: .top,
                values: monthMarkers.map(\.weekPosition)
            ) { value in
                AxisValueLabel(
                    anchor: .topLeading,
                    collisionResolution: .greedy(
                        priority: 1,
                        minimumSpacing: 6
                    )
                ) {
                    if let position = value.as(Double.self),
                       let marker = monthMarkers.first(where: {
                           $0.weekPosition == position
                       })
                    {
                        Text(
                            marker.date.formatted(
                                .dateTime.month(.abbreviated).locale(locale)
                            )
                        )
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 2.0, 4.0, 6.0]) { value in
                AxisValueLabel {
                    if let position = value.as(Double.self),
                       let date = weekdayDate(for: position)
                    {
                        Text(
                            date.formatted(
                                .dateTime.weekday(.narrow).locale(locale)
                            )
                        )
                    }
                }
            }
        }
        .frame(
            width: layoutPolicy.chartWidth,
            height: layoutPolicy.chartHeight
        )
        // Collapse the chart to one AX node after Charts has built its marks.
        // Hiding every mark individually prevents those marks from rendering
        // on current OS releases; the surrounding grid owns the spoken summary.
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(
            "home.heatmap.chart.\(snapshot.taskID.uuidString)"
        )
        .onAppear {
            withAnimation(AppMotion.chartReveal) {
                isRevealed = true
            }
        }
    }

    private var palette: ActivityHeatmapPalette {
        ActivityHeatmapPalette(
            colorHex: snapshot.colorHex,
            colorScheme: colorScheme,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    private var layoutPolicy: ActivityHeatmapLayoutPolicy {
        ActivityHeatmapLayoutPolicy(
            availableWidth: availableWidth,
            weekCount: snapshot.weeks.count
        )
    }

    private var monthMarkers: [ActivityHeatmapMonthMarker] {
        var previousMonth: DateComponents?
        return snapshot.weeks.enumerated().compactMap { index, week in
            guard let anchor = week.days.dropFirst(3).first?.date else {
                return nil
            }
            let month = calendar.dateComponents(
                [.era, .year, .month],
                from: anchor
            )
            guard month != previousMonth else { return nil }
            previousMonth = month
            return ActivityHeatmapMonthMarker(
                weekPosition: Double(index),
                date: anchor
            )
        }
    }

    private func weekdayDate(for position: Double) -> Date? {
        let index = 6 - Int(position.rounded())
        guard let days = snapshot.weeks.first?.days,
              days.indices.contains(index)
        else {
            return nil
        }
        return days[index].date
    }

    private func fillColor(for day: ActivityHeatmapDay) -> Color {
        guard !day.isFuture else { return .clear }
        return palette.color(for: isRevealed || reduceMotion ? day.intensity : .none)
    }
}

private struct ActivityHeatmapChartCell: Identifiable {
    let day: ActivityHeatmapDay
    let weekPosition: Double
    let weekdayPosition: Double

    var id: Date {
        day.id
    }
}

private struct ActivityHeatmapMonthMarker: Identifiable {
    let weekPosition: Double
    let date: Date

    var id: Double {
        weekPosition
    }
}
