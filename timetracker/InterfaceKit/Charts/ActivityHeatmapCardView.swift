import UIKit

/// One task's heatmap with its name, total, date range and legend.
final class ActivityHeatmapCardView: UIStackView {
    private let icon = IconTileView(size: 30)
    private let titleLabel = UILabel()
    private let metricLabel = UILabel()
    private let valueLabel = UILabel()
    private let header = UIStackView()
    private let grid = ActivityHeatmapGridView()
    private let rangeLabel = UILabel()
    private let palette = ActivityHeatmapPaletteView()
    private let footer = UIStackView()
    private let emptyLabel = UILabel()

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 10
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.numberOfLines = 0
        valueLabel.font = Theme.font(.subheadline, weight: .semibold, monospacedDigits: true)
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        emptyLabel.numberOfLines = 0
        for label in [metricLabel, rangeLabel, emptyLabel] {
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
        }
        for label in [titleLabel, metricLabel, valueLabel, rangeLabel, emptyLabel] {
            label.adjustsFontForContentSizeCategory = true
        }

        let titles = UIStackView(arrangedSubviews: [titleLabel, metricLabel])
        titles.axis = .vertical
        titles.spacing = 2
        for view in [icon, titles, valueLabel] { header.addArrangedSubview(view) }
        header.alignment = .center
        header.spacing = 10
        header.isAccessibilityElement = true
        header.accessibilityTraits = .header

        let legend = UIStackView(arrangedSubviews: [
            Self.legendLabel("home.heatmap.less"), palette, Self.legendLabel("home.heatmap.more"),
        ])
        legend.spacing = 4
        legend.alignment = .center
        legend.accessibilityElementsHidden = true
        legend.setContentHuggingPriority(.required, for: .horizontal)
        for view in [rangeLabel, legend] { footer.addArrangedSubview(view) }
        footer.spacing = 8

        for view in [header, grid, footer, emptyLabel] { addArrangedSubview(view) }
        updateFooterAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateFooterAxis()
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ snapshot: TaskActivityHeatmapSnapshot) {
        let id = snapshot.taskID.uuidString
        let metric = Self.metricTitle(snapshot.metric)
        let total = ActivityHeatmapValueFormatter.compact(
            snapshot.totalValue, metric: snapshot.metric, locale: .current
        )
        icon.configure(TaskVisualPresentation(iconName: snapshot.iconName, colorHex: snapshot.colorHex))
        titleLabel.text = snapshot.title
        metricLabel.text = metric
        // The unit is already in the metric's name.
        if case .quantity = snapshot.metric {
            valueLabel.text = snapshot.totalValue.formatted()
        } else {
            valueLabel.text = total
        }
        valueLabel.textColor = UIColor(hex: snapshot.colorHex) ?? .systemBlue
        header.accessibilityLabel = "\(snapshot.title), \(metric)"
        header.accessibilityValue = total

        grid.accessibilityIdentifier = "home.heatmap.grid.\(id)"
        grid.configure(snapshot, accessibilitySummary: String.localizedStringWithFormat(
            AppStrings.localized("home.heatmap.accessibilitySummaryFormat"),
            metric,
            total,
            Int64(snapshot.activeDayCount),
            ActivityHeatmapValueFormatter.compact(
                snapshot.maximumDailyValue, metric: snapshot.metric, locale: .current
            )
        ))
        rangeLabel.accessibilityIdentifier = "home.heatmap.range.\(id)"
        rangeLabel.text = String.localizedStringWithFormat(
            AppStrings.localized("home.heatmap.rangeFormat"),
            snapshot.interval.start.formatted(.dateTime.month(.abbreviated).year()),
            snapshot.today.formatted(.dateTime.month(.abbreviated).day().year())
        )
        palette.configure(colorHex: snapshot.colorHex)
        emptyLabel.isHidden = snapshot.hasActivity
        emptyLabel.text = String.localizedStringWithFormat(
            AppStrings.localized("home.heatmap.footer.noActivityFormat"), metric
        )
    }

    private func updateFooterAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        footer.axis = stacks ? .vertical : .horizontal
        footer.alignment = stacks ? .leading : .center
    }

    private static func legendLabel(_ key: String) -> UILabel {
        let label = UILabel()
        label.text = AppStrings.localized(key)
        label.font = .preferredFont(forTextStyle: .caption2)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        return label
    }

    private static func metricTitle(_ metric: ActivityHeatmapMetric) -> String {
        switch metric {
        case .trackedDuration:
            AppStrings.localized("home.heatmap.metric.duration")
        case .checklistCompletions:
            AppStrings.localized("home.heatmap.metric.checklist")
        case let .quantity(unitLabel):
            String.localizedStringWithFormat(AppStrings.localized("home.heatmap.metric.quantityFormat"), unitLabel)
        }
    }
}
