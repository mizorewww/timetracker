import SnapKit
import UIKit

/// Day, week or month, and which one: steps, a calendar and a way back to the
/// current period.
final class AnalyticsPeriodControl: UIView {
    private static let singleRowWidth: CGFloat = 640

    private let stack = UIStackView()
    private let navigator = UIStackView()
    private let segments = SegmentedControl()
    private let rangeMenu = UIButton(configuration: .bordered())
    private let previousButton = AnalyticsPeriodControl.button("chevron.backward", label: "analytics.period.previous")
    private let nextButton = AnalyticsPeriodControl.button("chevron.forward", label: "analytics.period.next")
    private let todayButton = UIButton(configuration: .plain())
    private let dateButton = UIButton(configuration: .gray())
    private let indicator = UIActivityIndicatorView(style: .medium)
    private let feedback = UISelectionFeedbackGenerator()
    private weak var session: AnalyticsSession?

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (index, range) in AnalyticsRange.allCases.enumerated() {
            segments.insertSegment(withTitle: range.displayName, at: index, animated: false)
        }
        segments.onlyAction(for: .valueChanged) { [weak self] in
            guard let self else { return }
            feedback.selectionChanged()
            session?.select(AnalyticsRange.allCases[segments.selectedSegmentIndex])
        }
        // One character alone makes a small target.
        segments.snp.makeConstraints { $0.width.greaterThanOrEqualTo(200) }
        rangeMenu.showsMenuAsPrimaryAction = true
        rangeMenu.changesSelectionAsPrimaryAction = true
        rangeMenu.configuration?.baseForegroundColor = .label
        for control in [segments, rangeMenu] {
            control.accessibilityLabel = AppStrings.localized("analytics.range")
        }

        previousButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.move(by: -1) }
        nextButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.move(by: 1) }
        todayButton.configuration?.title = AppStrings.localized("analytics.period.today")
        todayButton.accessibilityLabel = AppStrings.localized("analytics.period.returnToToday")
        todayButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.session?.returnToCurrentPeriod() }

        dateButton.configuration?.cornerStyle = .capsule
        dateButton.configuration?.baseForegroundColor = .label
        dateButton.accessibilityLabel = AppStrings.localized("analytics.period.select")
        dateButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.openCalendar() }
        indicator.hidesWhenStopped = false
        indicator.accessibilityLabel = AppStrings.localized("analytics.loading")

        stack.pin(to: self)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = AppStrings.localized("analytics.controls.title")
        arrange()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.arrange() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ session: AnalyticsSession, isRefreshing: Bool) {
        self.session = session
        accessibilityValue = session.periodTitle
        segments.selectedSegmentIndex = AnalyticsRange.allCases.firstIndex(of: session.range) ?? 0
        rangeMenu.menu = UIMenu(options: .singleSelection, children: AnalyticsRange.allCases.map { range in
            UIAction(title: range.displayName, state: range == session.range ? .on : .off) { [weak session] _ in
                session?.select(range)
            }
        })
        rangeMenu.accessibilityValue = session.range.displayName
        if dateButton.configuration?.title != session.periodTitle {
            dateButton.configuration?.title = session.periodTitle
            dateButton.accessibilityValue = session.periodTitle
        }
        nextButton.isEnabled = session.isCurrentPeriod == false
        if todayButton.isHidden != session.isCurrentPeriod {
            Motion.animate(self) { self.todayButton.isHidden = session.isCurrentPeriod }
        }
        // The indicator keeps its place, so the row does not shift.
        Motion.animate(indicator) { self.indicator.alpha = isRefreshing ? 1 : 0 }
        indicator.isAccessibilityElement = isRefreshing
        if isRefreshing { indicator.startAnimating() } else { indicator.stopAnimating() }
    }

    private func openCalendar() {
        guard let session else { return }
        DatePopover(mode: .date, date: session.referenceDate, range: (nil, session.now)) { [weak session] in
            session?.select($0)
        }.present(from: dateButton)
    }

    private func move(by periods: Int) {
        feedback.selectionChanged()
        session?.movePeriod(by: periods)
    }

    override func layoutSubviews() {
        let isSingleRow = bounds.width >= Self.singleRowWidth
            && traitCollection.preferredContentSizeCategory.isAccessibilityCategory == false
        stack.axis = isSingleRow ? .horizontal : .vertical
        stack.alignment = isSingleRow ? .center : .fill
        super.layoutSubviews()
    }

    private func arrange() {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        (stack.arrangedSubviews + navigator.arrangedSubviews).forEach { $0.removeFromSuperview() }
        // The list measures this before its first layout. Side by side, the date
        // would get no width and be measured one character a line.
        stack.axis = .vertical
        dateButton.configuration?.titleLineBreakMode = isAccessibilitySize ? .byWordWrapping : .byTruncatingTail
        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        if isAccessibilitySize {
            let buttons = UIStackView(arrangedSubviews: [previousButton, todayButton, nextButton, spacer, indicator])
            navigator.axis = .vertical
            navigator.alignment = .fill
            let date = UIStackView(arrangedSubviews: [dateButton, UIView()])
            for view in [date, buttons] { navigator.addArrangedSubview(view) }
        } else {
            navigator.axis = .horizontal
            navigator.alignment = .center
            for view in [previousButton, dateButton, nextButton, todayButton, spacer, indicator] {
                navigator.addArrangedSubview(view)
            }
        }
        stack.spacing = 8
        for view in [isAccessibilitySize ? rangeMenu : segments, navigator] { stack.addArrangedSubview(view) }
    }

    private static func button(_ symbol: String, label: String) -> UIButton {
        let button = UIButton(configuration: .plain())
        button.configuration?.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .body)
                .applying(UIImage.SymbolConfiguration(weight: .semibold))
        )
        button.accessibilityLabel = AppStrings.localized(label)
        button.toolTip = button.accessibilityLabel
        button.snp.makeConstraints { $0.size.greaterThanOrEqualTo(Theme.minimumTarget) }
        return button
    }
}
