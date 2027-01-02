import SnapKit
import UIKit

/// The days of one week. A swipe turns to another week and selects the same weekday there.
final class WeekStripViewController: UIPageViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    struct Days {
        var selected: Date
        var today: Date
        var calendar: Calendar
        /// Whether a day has a plan, a text or a record.
        var hasContent: (Date) -> Bool

        func weekStart(of day: Date) -> Date {
            calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
        }

        func day(_ offset: Int, from day: Date) -> Date {
            calendar.date(byAdding: .day, value: offset, to: day) ?? day
        }
    }

    /// Called only for a tap on a day or a swipe that turned the page.
    var onSelectDay: ((Date) -> Void)?
    var canDrop: ((any UIDropSession) -> Bool)?
    var onDrop: ((any UIDropSession, Date) -> Void)?
    private var days: Days?
    private var shownWeek: WeekViewController? { viewControllers?.first as? WeekViewController }

    init() {
        super.init(transitionStyle: .scroll, navigationOrientation: .horizontal)
        dataSource = self
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let hairline = UIView()
        hairline.backgroundColor = .separator
        view.addSubview(hairline)
        hairline.snp.makeConstraints { make in
            make.horizontalEdges.bottom.equalToSuperview()
            make.height.equalTo(0.5)
        }
        view.snp.makeConstraints { $0.height.equalTo(height) }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.view.snp.updateConstraints { $0.height.equalTo(controller.height) }
        }
    }

    private var height: CGFloat { traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 92 : 76 }

    func configure(_ days: Days) {
        self.days = days
        let start = days.weekStart(of: days.selected)
        guard let shownWeek else { return setViewControllers([week(from: start, days)], direction: .forward, animated: false) }
        guard shownWeek.start != start else { return shownWeek.configure(days) }
        // Only a neighboring week slides in: after a longer way the pages kept next to it would be the wrong ones.
        let isNeighbor = [-7, 7].contains { days.day($0, from: shownWeek.start) == start }
        setViewControllers(
            [week(from: start, days)],
            direction: start > shownWeek.start ? .forward : .reverse,
            animated: isNeighbor && view.window != nil
        )
    }

    private func week(from start: Date, _ days: Days) -> WeekViewController {
        let week = WeekViewController(start: start, days: days)
        week.onSelectDay = { [weak self] in self?.onSelectDay?($0) }
        week.canDrop = { [weak self] in self?.canDrop?($0) ?? false }
        week.onDrop = { [weak self] in self?.onDrop?($0, $1) }
        // At the edge the system would scroll the pages for a drag and leave them between two weeks.
        week.onDragOver = { [weak self] isOver in self?.view.subviews.lazy.compactMap { $0 as? UIScrollView }.first?.isScrollEnabled = !isOver }
        return week
    }

    private func neighbor(of controller: UIViewController, by offset: Int) -> UIViewController? {
        guard let days, let week = controller as? WeekViewController else { return nil }
        return self.week(from: days.day(offset, from: week.start), days)
    }

    func pageViewController(_: UIPageViewController, viewControllerBefore controller: UIViewController) -> UIViewController? {
        neighbor(of: controller, by: -7)
    }

    func pageViewController(_: UIPageViewController, viewControllerAfter controller: UIViewController) -> UIViewController? {
        neighbor(of: controller, by: 7)
    }

    /// Comes only after a swipe, never after `setViewControllers` or a new size.
    func pageViewController(
        _: UIPageViewController, didFinishAnimating _: Bool, previousViewControllers _: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let days, let shownWeek else { return }
        let weekday = days.calendar.dateComponents([.day], from: days.weekStart(of: days.selected), to: days.selected).day ?? 0
        onSelectDay?(days.day(weekday, from: shownWeek.start))
    }
}

private final class WeekViewController: UIViewController {
    let start: Date
    var onSelectDay: ((Date) -> Void)?
    var canDrop: ((any UIDropSession) -> Bool)?
    var onDrop: ((any UIDropSession, Date) -> Void)?
    var onDragOver: ((Bool) -> Void)?
    private var days: WeekStripViewController.Days
    private let dayViews = (0 ..< 7).map { _ in WeekDayView() }

    init(start: Date, days: WeekStripViewController.Days) {
        self.start = start
        self.days = days
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let row = UIStackView(arrangedSubviews: dayViews)
        row.distribution = .fillEqually
        view.addSubview(row)
        row.snp.makeConstraints { $0.edges.equalToSuperview() }
        configure(days)
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let offset: Int
        switch direction {
        case .left, .next: offset = 7
        case .right, .previous: offset = -7
        default: return false
        }
        onSelectDay?(days.day(offset, from: days.selected))
        return true
    }

    func configure(_ days: WeekStripViewController.Days) {
        self.days = days
        guard isViewLoaded else { return }
        for (offset, view) in dayViews.enumerated() {
            let day = days.day(offset, from: start)
            view.configure(
                day: day,
                isToday: days.calendar.isDate(day, inSameDayAs: days.today),
                isSelected: days.calendar.isDate(day, inSameDayAs: days.selected),
                hasContent: days.hasContent(day),
                calendar: days.calendar
            )
            view.onlyAction(for: .touchUpInside) { [weak self] in
                UISelectionFeedbackGenerator().selectionChanged()
                self?.onSelectDay?(day)
            }
            view.canDrop = { [weak self] in self?.canDrop?($0) ?? false }
            view.onDrop = { [weak self] in self?.onDrop?($0, day) }
            view.onDragOver = { [weak self] in self?.onDragOver?($0) }
        }
    }
}

private final class WeekDayView: UIControl, UIDropInteractionDelegate {
    var canDrop: ((any UIDropSession) -> Bool)?
    var onDrop: ((any UIDropSession) -> Void)?
    var onDragOver: ((Bool) -> Void)?

    private let weekdayLabel = UILabel()
    private let circleView = CircleBadgeView()
    private let numberLabel = UILabel()
    private let dotView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        layer.cornerRadius = 12
        addInteraction(UIDropInteraction(delegate: self))
        // Holding a dragged item over a day shows that day, if it can be dropped there.
        addInteraction(UISpringLoadedInteraction(interactionBehavior: nil, interactionEffect: NoSpringLoadedEffect()) { [weak self] _, _ in
            if self?.backgroundColor != nil { self?.sendActions(for: .touchUpInside) }
        })

        weekdayLabel.font = Theme.font(.caption2, weight: .medium)
        numberLabel.font = Theme.font(.callout, weight: .semibold, monospacedDigits: true)
        for label in [weekdayLabel, numberLabel] {
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .accessibilityMedium
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.72
        }

        circleView.addSubview(numberLabel)
        numberLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.greaterThanOrEqualToSuperview().inset(2)
        }
        circleView.snp.makeConstraints { $0.size.equalTo(circleSize) }
        dotView.backgroundColor = .secondaryLabel
        dotView.layer.cornerRadius = 3
        dotView.snp.makeConstraints { $0.size.equalTo(6) }

        let stack = UIStackView(arrangedSubviews: [weekdayLabel, circleView, dotView])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.lessThanOrEqualToSuperview()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.circleView.snp.updateConstraints { $0.size.equalTo(view.circleSize) }
        }
    }

    /// Also what cannot be dropped here: the pages would take it for themselves and scroll at the edge.
    func dropInteraction(_: UIDropInteraction, canHandle _: any UIDropSession) -> Bool { true }
    func dropInteraction(_: UIDropInteraction, sessionDidEnter session: any UIDropSession) {
        guard canDrop?(session) == true else { return }
        backgroundColor = UIColor { .tintColor.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.36 : 0.18) }
        TimelineDragPayload.hover(over: self, isInside: true, in: session)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidExit session: any UIDropSession) {
        backgroundColor = nil
        TimelineDragPayload.hover(over: self, isInside: false, in: session)
        onDragOver?(false)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidEnd _: any UIDropSession) {
        backgroundColor = nil
        onDragOver?(false)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
        // The day before is left only after this one was entered.
        onDragOver?(true)
        return .init(operation: canDrop?(session) == true ? .move : .cancel)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: any UIDropSession) { onDrop?(session) }

    private var circleSize: CGFloat { traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 42 : 34 }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(day: Date, isToday: Bool, isSelected: Bool, hasContent: Bool, calendar: Calendar) {
        weekdayLabel.text = calendar.shortStandaloneWeekdaySymbols[calendar.component(.weekday, from: day) - 1]
        numberLabel.text = "\(calendar.component(.day, from: day))"

        if isSelected, isToday {
            weekdayLabel.textColor = .tintColor; circleView.backgroundColor = .tintColor
            // With more contrast the tint is lighter in the dark, and white would have less.
            numberLabel.textColor = UIColor { $0.accessibilityContrast == .high ? .systemBackground : .white }
        } else if isSelected {
            weekdayLabel.textColor = .label; circleView.backgroundColor = .label; numberLabel.textColor = .systemBackground
        } else if isToday {
            weekdayLabel.textColor = .tintColor
            circleView.backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
            numberLabel.textColor = .tintColor
        } else {
            weekdayLabel.textColor = .secondaryLabel; circleView.backgroundColor = .clear; numberLabel.textColor = .label
        }

        // Hidden it would let the number move.
        dotView.alpha = hasContent ? 1 : 0

        accessibilityIdentifier = "home.week.day.\(TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone))"
        let spoken = day.formatted(Date.FormatStyle(calendar: calendar).month(.wide).day().weekday(.wide))
        accessibilityLabel = isToday ? "\(spoken), \(AppStrings.today)" : spoken
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

/// The system's own effect darkens the day until it cannot be read.
private final class NoSpringLoadedEffect: NSObject, UISpringLoadedInteractionEffect {
    func interaction(_: UISpringLoadedInteraction, didChangeWith _: any UISpringLoadedInteractionContext) {}
}

private final class CircleBadgeView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}
