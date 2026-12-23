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
        gross.value = DurationFormatter.compact(snapshot.overview.grossSeconds)
        wall.value = DurationFormatter.compact(snapshot.overview.wallSeconds)
        focus.value = "\(snapshot.overview.pomodoroCount)"
        average.value = DurationFormatter.compact(snapshot.rhythm.dailyAverageGrossSeconds)
        overlap.value = "\(Int((snapshot.quality.overlapRatio * 100).rounded()))%"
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
    private let valueLabel = UILabel()
    private let nameLabel = UILabel()

    init(
        font: UIFont = Theme.font(.body, weight: .semibold, monospacedDigits: true),
        label: String,
        labelStyle: UIFont.TextStyle = .caption2
    ) {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 2
        valueLabel.font = font
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.6
        nameLabel.text = AppStrings.localized(label)
        nameLabel.font = .preferredFont(forTextStyle: labelStyle)
        nameLabel.textColor = .secondaryLabel
        nameLabel.numberOfLines = 0
        for label in [valueLabel, nameLabel] {
            label.adjustsFontForContentSizeCategory = true
            addArrangedSubview(label)
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var value = "" {
        didSet { valueLabel.text = value }
    }

    var isTrailing = false {
        didSet { alignment = isTrailing ? .trailing : .fill }
    }

    var spokenText: String {
        "\(value) \(nameLabel.text ?? "")"
    }
}
