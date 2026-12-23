import UIKit

/// The period at a glance: gross and wall time, focus rounds, daily average
/// and overlap.
final class AnalyticsSummaryView: UIStackView {
    private let gross = MetricView(
        font: Theme.font(.largeTitle, weight: .semibold, monospacedDigits: true),
        label: "analytics.summary.grossLabel",
        labelStyle: .subheadline
    )
    private let wall = MetricView(
        font: Theme.font(.title3, weight: .semibold, monospacedDigits: true),
        label: "analytics.summary.wallLabel",
        labelStyle: .footnote
    )
    private let focus = MetricView(label: "analytics.summary.focusRuns")
    private let average = MetricView(label: "analytics.summary.dailyAverage")
    private let overlap = MetricView(label: "analytics.quality.overlapRatio")
    private let headline = UIStackView()
    private let details = UIStackView()

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 14
        for view in [gross, wall] { headline.addArrangedSubview(view) }
        for view in [focus, average, overlap] { details.addArrangedSubview(view) }
        wall.setContentHuggingPriority(.required, for: .horizontal)
        for view in [headline, details] { addArrangedSubview(view) }
        isAccessibilityElement = true
        accessibilityIdentifier = "analytics.summary"
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ snapshot: AnalyticsSnapshot) {
        let overview = snapshot.overview
        let averageSeconds = snapshot.rhythm.dailyAverageGrossSeconds
        let overlapPercent = Int((snapshot.quality.overlapRatio * 100).rounded())
        gross.show(DurationFormatter.compact(overview.grossSeconds), amount: overview.grossSeconds)
        wall.show(DurationFormatter.compact(overview.wallSeconds), amount: overview.wallSeconds)
        focus.show("\(overview.pomodoroCount)", amount: overview.pomodoroCount)
        average.show(DurationFormatter.compact(averageSeconds), amount: averageSeconds)
        overlap.show("\(overlapPercent)%", amount: overlapPercent)
        accessibilityLabel = [gross, wall, focus, average, overlap].map(\.spokenText).joined(separator: ", ")
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        headline.axis = stacks ? .vertical : .horizontal
        headline.alignment = stacks ? .leading : .lastBaseline
        headline.spacing = stacks ? 14 : 12
        details.axis = stacks ? .vertical : .horizontal
        details.alignment = stacks ? .leading : .top
        details.distribution = stacks ? .fill : .fillEqually
        details.spacing = stacks ? 8 : 14
        wall.isTrailing = stacks == false
    }
}

private final class MetricView: UIStackView {
    private let rolling = RollingLabel()
    private let nameLabel = UILabel()
    private var amount = 0

    init(
        font: UIFont = Theme.font(.body, weight: .semibold, monospacedDigits: true),
        label: String,
        labelStyle: UIFont.TextStyle = .caption2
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
