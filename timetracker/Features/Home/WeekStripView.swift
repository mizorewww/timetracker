import SnapKit
import UIKit

/// Horizontal 7-day week strip pinned beneath the navigation bar.
/// Swipe left/right to move by week; every day offers at least a 44 × 44 pt hit target.
final class WeekStripView: UIView, UIScrollViewDelegate {
    var onSelectDay: ((Date) -> Void)?
    var onShiftWeek: ((Int) -> Void)?

    private let scrollView = UIScrollView()
    private let pagesStack = UIStackView()
    private let pages: [WeekStripPageView] = [WeekStripPageView(), WeekStripPageView(), WeekStripPageView()]
    private let bottomHairline = UIView()

    private var selectedDay = Calendar.current.startOfDay(for: Date())
    private var today = Calendar.current.startOfDay(for: Date())
    private var markedDayKeys: Set<String> = []
    private var lastLayoutWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground

        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bounces = true
        scrollView.delegate = self

        pagesStack.axis = .horizontal
        pagesStack.distribution = .fillEqually
        for page in pages {
            page.onSelectDay = { [weak self] date in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.onSelectDay?(date)
            }
            pagesStack.addArrangedSubview(page)
        }

        scrollView.addSubview(pagesStack)
        addSubview(scrollView)
        bottomHairline.backgroundColor = .separator
        addSubview(bottomHairline)

        scrollView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(bottomHairline.snp.top)
        }
        pagesStack.snp.makeConstraints { make in
            make.edges.equalTo(scrollView.contentLayoutGuide)
            make.height.equalTo(scrollView.frameLayoutGuide)
            make.width.equalTo(scrollView.frameLayoutGuide).multipliedBy(3)
        }
        bottomHairline.snp.makeConstraints { make in
            make.horizontalEdges.bottom.equalToSuperview()
            make.height.equalTo(0.5)
        }

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: AppStrings.localized("today.week.previous")) { [weak self] _ in
                self?.onShiftWeek?(-1)
                return true
            },
            UIAccessibilityCustomAction(name: AppStrings.localized("today.week.next")) { [weak self] _ in
                self?.onShiftWeek?(1)
                return true
            },
        ]
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = scrollView.bounds.width
        if width > 0, abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            recenterWithoutAnimation()
        }
    }

    func configure(
        selectedDay: Date,
        today: Date,
        markedDayKeys: Set<String>,
        calendar: Calendar = .current
    ) {
        self.selectedDay = calendar.startOfDay(for: selectedDay)
        self.today = calendar.startOfDay(for: today)
        self.markedDayKeys = markedDayKeys

        let currentWeekStart = weekStart(containing: self.selectedDay, calendar: calendar)
        let offsets = [-7, 0, 7]
        for (page, offset) in zip(pages, offsets) {
            let start = calendar.date(byAdding: .day, value: offset, to: currentWeekStart) ?? currentWeekStart
            page.configure(
                weekStart: start,
                selectedDay: self.selectedDay,
                today: self.today,
                markedDayKeys: markedDayKeys,
                calendar: calendar
            )
        }
        recenterWithoutAnimation()
    }

    /// Returns the 21 day keys rendered across the previous, current, and next week.
    static func visibleDayKeys(around selectedDay: Date, calendar: Calendar = .current) -> [Date] {
        let anchor = Self.weekStart(containing: selectedDay, calendar: calendar)
        let start = calendar.date(byAdding: .day, value: -7, to: anchor) ?? anchor
        return (0 ..< 21).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    private func weekStart(containing day: Date, calendar: Calendar) -> Date {
        Self.weekStart(containing: day, calendar: calendar)
    }

    private static func weekStart(containing day: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
    }

    private func recenterWithoutAnimation() {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        if abs(scrollView.contentOffset.x - width) > 0.5 {
            scrollView.setContentOffset(CGPoint(x: width, y: 0), animated: false)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        handlePageShift(scrollView)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        handlePageShift(scrollView)
    }

    private func handlePageShift(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let pageIndex = Int((scrollView.contentOffset.x / width).rounded())
        if pageIndex == 0 {
            onShiftWeek?(-1)
        } else if pageIndex == 2 {
            onShiftWeek?(1)
        } else {
            recenterWithoutAnimation()
        }
    }
}

private final class WeekStripPageView: UIView {
    var onSelectDay: ((Date) -> Void)?

    private let stack = UIStackView()
    private let dayButtons: [WeekDayButton] = (0 ..< 7).map { _ in WeekDayButton() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .fill
        stack.spacing = 2
        for button in dayButtons {
            stack.addArrangedSubview(button)
        }
        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(4)
            make.bottom.equalToSuperview().inset(6)
            make.horizontalEdges.equalToSuperview().inset(8)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(
        weekStart: Date,
        selectedDay: Date,
        today: Date,
        markedDayKeys: Set<String>,
        calendar: Calendar
    ) {
        let weekdaySymbols = calendar.shortStandaloneWeekdaySymbols
        for index in 0 ..< 7 {
            guard let date = calendar.date(byAdding: .day, value: index, to: weekStart) else { continue }
            let day = calendar.startOfDay(for: date)
            let weekdayIndex = calendar.component(.weekday, from: day) - 1
            let weekdayText = weekdaySymbols.indices.contains(weekdayIndex) ? weekdaySymbols[weekdayIndex] : ""
            let dayNumber = calendar.component(.day, from: day)
            let dayKey = TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone)
            let isToday = calendar.isDate(day, inSameDayAs: today)
            let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)
            let hasActivity = markedDayKeys.contains(dayKey)

            let button = dayButtons[index]
            button.configure(
                weekday: weekdayText,
                dayNumber: dayNumber,
                fullDate: day,
                isToday: isToday,
                isSelected: isSelected,
                hasActivity: hasActivity,
                dayKey: dayKey,
                calendar: calendar
            )
            button.onlyAction(for: .primaryActionTriggered) { [weak self] in
                self?.onSelectDay?(day)
            }
        }
    }
}

private final class WeekDayButton: PressableButton {
    private let stack = UIStackView()
    private let weekdayLabel = UILabel()
    private let circleView = CircleBadgeView()
    private let numberLabel = UILabel()
    private let dotView = UIView()
    private var circleSizeConstraint: Constraint?

    override init(frame: CGRect) {
        super.init(frame: frame)

        weekdayLabel.font = Theme.font(.caption2, weight: .medium)
        weekdayLabel.textAlignment = .center
        weekdayLabel.adjustsFontForContentSizeCategory = true
        weekdayLabel.maximumContentSizeCategory = .accessibilityMedium
        weekdayLabel.adjustsFontSizeToFitWidth = true
        weekdayLabel.minimumScaleFactor = 0.72

        circleView.isUserInteractionEnabled = false
        circleView.layer.cornerCurve = .circular

        numberLabel.font = Theme.font(.callout, weight: .semibold, monospacedDigits: true)
        numberLabel.textAlignment = .center
        numberLabel.adjustsFontForContentSizeCategory = true
        numberLabel.maximumContentSizeCategory = .accessibilityMedium
        numberLabel.adjustsFontSizeToFitWidth = true
        numberLabel.minimumScaleFactor = 0.75

        circleView.addSubview(numberLabel)
        numberLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.greaterThanOrEqualToSuperview().inset(2)
        }
        circleView.snp.makeConstraints { make in
            circleSizeConstraint = make.size.equalTo(34).constraint
        }

        dotView.isUserInteractionEnabled = false
        dotView.layer.cornerRadius = 2.5
        dotView.snp.makeConstraints { make in
            make.size.equalTo(5)
        }

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(weekdayLabel)
        stack.addArrangedSubview(circleView)
        stack.addArrangedSubview(dotView)

        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.top.greaterThanOrEqualToSuperview().offset(3)
            make.bottom.lessThanOrEqualToSuperview().inset(3)
            make.horizontalEdges.lessThanOrEqualToSuperview()
        }
        snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(60)
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.updateCircleSize()
        }
        updateCircleSize()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
    }

    private func updateCircleSize() {
        let size: CGFloat = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 42 : 34
        circleSizeConstraint?.update(offset: size)
    }

    func configure(
        weekday: String,
        dayNumber: Int,
        fullDate: Date,
        isToday: Bool,
        isSelected: Bool,
        hasActivity: Bool,
        dayKey: String,
        calendar: Calendar
    ) {
        weekdayLabel.text = weekday
        numberLabel.text = "\(dayNumber)"

        if isSelected, isToday {
            weekdayLabel.textColor = .tintColor
            circleView.backgroundColor = .tintColor
            numberLabel.textColor = .white
        } else if isSelected {
            weekdayLabel.textColor = .label
            circleView.backgroundColor = .label
            numberLabel.textColor = .systemBackground
        } else if isToday {
            weekdayLabel.textColor = .tintColor
            circleView.backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
            numberLabel.textColor = .tintColor
        } else {
            weekdayLabel.textColor = .secondaryLabel
            circleView.backgroundColor = .clear
            numberLabel.textColor = .label
        }

        dotView.alpha = hasActivity ? 1 : 0
        dotView.backgroundColor = isToday ? .tintColor : .tertiaryLabel

        accessibilityIdentifier = "home.week.day.\(dayKey)"
        let spokenDate = fullDate.formatted(
            Date.FormatStyle(calendar: calendar)
                .month(.wide)
                .day()
                .weekday(.wide)
        )
        accessibilityLabel = isToday ? "\(spokenDate), \(AppStrings.localized("today.date.today"))" : spokenDate
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

private final class CircleBadgeView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}
