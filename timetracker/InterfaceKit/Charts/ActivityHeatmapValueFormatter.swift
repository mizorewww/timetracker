import Foundation

enum ActivityHeatmapValueFormatter {
    static func compact(_ value: Int, metric: ActivityHeatmapMetric) -> String {
        switch metric {
        case .trackedDuration:
            DurationFormatter.compact(value)
        case .checklistCompletions:
            String.localizedStringWithFormat(
                AppStrings.localized("home.heatmap.checklistValueFormat"),
                Int64(value)
            )
        case let .quantity(unitLabel):
            String.localizedStringWithFormat(
                AppStrings.localized("home.heatmap.quantityValueFormat"),
                Int64(value),
                unitLabel
            )
        }
    }

    static func spoken(_ value: Int, metric: ActivityHeatmapMetric) -> String {
        switch metric {
        case .trackedDuration:
            DurationFormatter.spoken(value)
        case .checklistCompletions, .quantity:
            compact(value, metric: metric)
        }
    }
}
