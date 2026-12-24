import UIKit

/// The period at a glance: gross and wall time.
final class AnalyticsSummaryView: UIStackView {
    private let gross = MetricView(
        font: Theme.font(.largeTitle, weight: .semibold, monospacedDigits: true),
        label: "metric.grossTime",
        labelStyle: .subheadline
    )
    private let wall = MetricView(
        font: Theme.font(.title3, weight: .semibold, monospacedDigits: true),
        label: "metric.wallTime",
        labelStyle: .footnote
    )

    init() {
        super.init(frame: .zero)
        for view in [gross, wall] { addArrangedSubview(view) }
        wall.setContentHuggingPriority(.required, for: .horizontal)
        isAccessibilityElement = true
        accessibilityIdentifier = "analytics.summary"
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ overview: AnalyticsOverview) {
        gross.show(DurationFormatter.compact(overview.grossSeconds), amount: overview.grossSeconds)
        wall.show(DurationFormatter.compact(overview.wallSeconds), amount: overview.wallSeconds)
        accessibilityLabel = [gross, wall].map(\.spokenText).joined(separator: ", ")
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        axis = stacks ? .vertical : .horizontal
        alignment = stacks ? .leading : .lastBaseline
        spacing = stacks ? 14 : 12
        wall.isTrailing = stacks == false
    }
}

private final class MetricView: UIStackView {
    private let rolling = RollingLabel()
    private let nameLabel = UILabel()
    private var amount = 0

    init(
        font: UIFont,
        label: String,
        labelStyle: UIFont.TextStyle
    ) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 2
        let valueLabel = rolling.label
        valueLabel.font = font
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.6
        nameLabel.text = AppStrings.localized(label)
        nameLabel.font = .preferredFont(forTextStyle: labelStyle)
        nameLabel.textColor = .secondaryLabel
        nameLabel.numberOfLines = 0
        for label in [valueLabel, nameLabel] { label.adjustsFontForContentSizeCategory = true }
        for view in [rolling, nameLabel] { addArrangedSubview(view) }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ value: String, amount: Int) {
        rolling.label.setText(value, isIncrease: amount > self.amount)
        self.amount = amount
    }

    var isTrailing = false {
        didSet { alignment = isTrailing ? .trailing : .fill }
    }

    var spokenText: String {
        [rolling.label.text, nameLabel.text].compactMap(\.self).joined(separator: " ")
    }
}
