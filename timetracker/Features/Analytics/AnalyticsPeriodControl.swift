import SnapKit
import UIKit

/// Day, week or month, and which one: steps, a date picker and a way back to
/// the current period.
final class AnalyticsPeriodControl: UIView {
    private static let singleRowWidth: CGFloat = 640

    private let stack = UIStackView()
    private let navigator = UIStackView()
    private let segments = UISegmentedControl()
    private let rangeMenu = UIButton(configuration: .bordered())
    private let previousButton = AnalyticsPeriodControl.button("chevron.backward", label: "analytics.period.previous")
    private let nextButton = AnalyticsPeriodControl.button("chevron.forward", label: "analytics.period.next")
    private let todayButton = UIButton(configuration: .plain())
    private let datePicker = UIDatePicker()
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
        rangeMenu.showsMenuAsPrimaryAction = true
        rangeMenu.changesSelectionAsPrimaryAction = true
        for control in [segments, rangeMenu] {
            control.accessibilityLabel = AppStrings.localized("analytics.range")
            control.accessibilityIdentifier = "analytics.range"
        }

        previousButton.accessibilityIdentifier = "analytics.period.previous"
        previousButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.move(by: -1) }
        nextButton.accessibilityIdentifier = "analytics.period.next"
        nextButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.move(by: 1) }
        todayButton.configuration?.title = AppStrings.localized("analytics.period.today")
        todayButton.accessibilityLabel = AppStrings.localized("analytics.period.returnToToday")
        todayButton.accessibilityIdentifier = "analytics.period.today"
        todayButton.onlyAction(for: .primaryActionTriggered) { [weak self] in self?.session?.returnToCurrentPeriod() }

        datePicker.datePickerMode = .date
        datePicker.preferredDatePickerStyle = .compact
        // The compact style reports no width of its own and would take the row's.
        datePicker.snp.makeConstraints { $0.width.equalTo(0).priority(.low) }
        datePicker.accessibilityLabel = AppStrings.localized("analytics.period.select")
        datePicker.accessibilityIdentifier = "analytics.period.date"
        datePicker.onlyAction(for: .valueChanged) { [weak self] in
            guard let self else { return }
            session?.select(datePicker.date)
        }
        indicator.hidesWhenStopped = false
        indicator.accessibilityLabel = AppStrings.localized("analytics.loading")

        stack.pin(to: self)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = AppStrings.localized("analytics.controls.title")
        accessibilityIdentifier = "analytics.periodFilter"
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
        // This runs every minute, and may not turn an open calendar back.
        if datePicker.maximumDate.map({ Calendar.current.isDate($0, inSameDayAs: session.now) }) != true {
            datePicker.maximumDate = session.now
        }
        if Calendar.current.isDate(datePicker.date, inSameDayAs: session.referenceDate) == false {
            datePicker.setDate(session.referenceDate, animated: window != nil)
        }
        nextButton.isEnabled = session.isCurrentPeriod == false
        if todayButton.isHidden != session.isCurrentPeriod {
            Motion.animate(self) { self.todayButton.isHidden = session.isCurrentPeriod }
        }
        // The indicator keeps its place, so the row does not shift.
        Motion.animate(indicator) { self.indicator.alpha = isRefreshing ? 1 : 0 }
        indicator.isAccessibilityElement = isRefreshing
        indicator.accessibilityIdentifier = isRefreshing ? "analytics.refreshing" : "analytics.refreshing.idle"
        if isRefreshing { indicator.startAnimating() } else { indicator.stopAnimating() }
    }

    private func move(by periods: Int) {
        feedback.selectionChanged()
        session?.movePeriod(by: periods)
    }

    override func layoutSubviews() {
        let isSingleRow = bounds.width >= Self.singleRowWidth
            && traitCollection.preferredContentSizeCategory.isAccessibilityCategory == false
        stack.axis = isSingleRow ? .horizontal : .vertical
        super.layoutSubviews()
    }

    private func arrange() {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        (stack.arrangedSubviews + navigator.arrangedSubviews).forEach { $0.removeFromSuperview() }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        if isAccessibilitySize {
            let buttons = UIStackView(arrangedSubviews: [previousButton, todayButton, nextButton, spacer, indicator])
            navigator.axis = .vertical
            navigator.alignment = .fill
            let date = UIStackView(arrangedSubviews: [datePicker, UIView()])
            for view in [date, buttons] { navigator.addArrangedSubview(view) }
        } else {
            navigator.axis = .horizontal
            navigator.alignment = .center
            for view in [previousButton, datePicker, nextButton, todayButton, spacer, indicator] {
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
