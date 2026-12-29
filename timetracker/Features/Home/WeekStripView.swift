import SnapKit
import UIKit

/// Horizontal week-aligned paging `UICollectionView`.
/// Swiping snaps to week boundaries and selects the same weekday in the landed week.
final class WeekStripView: UIView, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDropDelegate {
    private static let halfSpanWeeks = 2600
    private static let totalWeeks = halfSpanWeeks * 2 + 1

    var onSelectDay: ((Date) -> Void)?
    var canDrop: ((any UIDropSession) -> Bool)?
    var onDrop: ((any UIDropSession, Date) -> Void)?

    private let collectionView: UICollectionView
    private let bottomHairline = UIView()
    private var heightConstraint: Constraint?
    private var calendar = Calendar.current
    private var originWeekStart: Date
    private var selectedDay = Calendar.current.startOfDay(for: Date())
    private var today = Calendar.current.startOfDay(for: Date())
    private var hasActivity: (Date, String) -> Bool = { _, _ in false }
    private var lastLayoutWidth: CGFloat = 0

    override init(frame: CGRect) {
        let anchor = Self.weekStart(containing: Date(), calendar: Calendar.current)
        originWeekStart = Calendar.current.date(byAdding: .day, value: -Self.halfSpanWeeks * 7, to: anchor) ?? anchor
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout())
        super.init(frame: frame)
        backgroundColor = .systemBackground

        collectionView.backgroundColor = .clear
        collectionView.isPagingEnabled = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.scrollsToTop = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dropDelegate = self
        // Holding a dragged item over a day shows that day.
        collectionView.isSpringLoaded = true
        collectionView.register(WeekDayCell.self, forCellWithReuseIdentifier: WeekDayCell.reuseID)

        bottomHairline.backgroundColor = .separator
        addSubview(collectionView)
        addSubview(bottomHairline)
        collectionView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(bottomHairline.snp.top)
            heightConstraint = make.height.equalTo(72).constraint
        }
        bottomHairline.snp.makeConstraints { make in
            make.horizontalEdges.bottom.equalToSuperview()
            make.height.equalTo(0.5)
        }

        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: AppStrings.localized("today.week.previous")) { [weak self] _ in
                self?.shiftWeek(by: -1); return true
            },
            UIAccessibilityCustomAction(name: AppStrings.localized("today.week.next")) { [weak self] _ in
                self?.shiftWeek(by: 1); return true
            },
        ]
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateHeight() }
        updateHeight()
    }

    var isCollapsed = false { didSet { updateHeight() } }

    private func updateHeight() {
        heightConstraint?.update(offset: isCollapsed ? 0 : traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 88 : 72)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = collectionView.bounds.width
        if width > 0, abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            // The days keep the width from before a sidebar appeared until they are laid out again.
            collectionView.collectionViewLayout.invalidateLayout()
            collectionView.layoutIfNeeded()
            scrollToWeek(containing: selectedDay, animated: false)
        }
    }

    func configure(selectedDay: Date, today: Date, calendar: Calendar = .current, hasActivity: @escaping (Date, String) -> Bool) {
        self.calendar = calendar
        self.selectedDay = calendar.startOfDay(for: selectedDay)
        self.today = calendar.startOfDay(for: today)
        self.hasActivity = hasActivity
        scrollToWeek(containing: self.selectedDay, animated: window != nil && lastLayoutWidth > 0)
        for indexPath in collectionView.indexPathsForVisibleItems {
            if let cell = collectionView.cellForItem(at: indexPath) as? WeekDayCell { configureCell(cell, at: indexPath) }
        }
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { Self.totalWeeks * 7 }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: WeekDayCell.reuseID, for: indexPath
        ) as? WeekDayCell else { return UICollectionViewCell() }
        configureCell(cell, at: indexPath)
        return cell
    }

    /// A week made ready off screen may be older than the selection.
    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if let cell = cell as? WeekDayCell { configureCell(cell, at: indexPath) }
    }

    /// Only `selectedDay` tells which day is chosen. A selection of the list's own
    /// would stay on a day tapped earlier.
    func collectionView(_: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        UISelectionFeedbackGenerator().selectionChanged()
        onSelectDay?(date(forItem: indexPath.item))
        return false
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        canDrop?(session) ?? false
    }

    func collectionView(
        _: UICollectionView, dropSessionDidUpdate _: any UIDropSession, withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
        destination == nil
            ? .init(operation: .cancel)
            : .init(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let destination = coordinator.destinationIndexPath else { return }
        onDrop?(coordinator.session, date(forItem: destination.item))
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { selectLandedWeek(scrollView) }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { selectLandedWeek(scrollView) }

    private static func makeLayout() -> UICollectionViewLayout {
        let item = NSCollectionLayoutItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1.0 / 7.0), heightDimension: .fractionalHeight(1.0))
        )
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(widthDimension: .fractionalWidth(1.0), heightDimension: .fractionalHeight(1.0)),
            repeatingSubitem: item, count: 7
        )
        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.scrollDirection = .horizontal
        return UICollectionViewCompositionalLayout(section: NSCollectionLayoutSection(group: group), configuration: config)
    }

    private static func weekStart(containing day: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? calendar.startOfDay(for: day)
    }

    private func date(forItem item: Int) -> Date {
        calendar.date(byAdding: .day, value: item, to: originWeekStart) ?? originWeekStart
    }

    private func dayOffset(of day: Date) -> Int {
        calendar.dateComponents([.day], from: originWeekStart, to: calendar.startOfDay(for: day)).day ?? 0
    }

    private func scrollToWeek(containing day: Date, animated: Bool) {
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        let week = min(max(0, dayOffset(of: day) / 7), Self.totalWeeks - 1)
        let targetX = CGFloat(week) * width
        guard abs(collectionView.contentOffset.x - targetX) > 1 else { return }
        collectionView.setContentOffset(CGPoint(x: targetX, y: 0), animated: animated)
    }

    private func selectLandedWeek(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let landedWeek = min(max(0, Int((scrollView.contentOffset.x / width).rounded())), Self.totalWeeks - 1)
        let offset = dayOffset(of: selectedDay)
        guard landedWeek != offset / 7 else { return }
        onSelectDay?(date(forItem: landedWeek * 7 + ((offset % 7) + 7) % 7))
    }

    private func shiftWeek(by delta: Int) {
        if let target = calendar.date(byAdding: .day, value: delta * 7, to: selectedDay) { onSelectDay?(target) }
    }

    private func configureCell(_ cell: WeekDayCell, at indexPath: IndexPath) {
        let day = date(forItem: indexPath.item)
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let weekdayIndex = calendar.component(.weekday, from: day) - 1
        let dayKey = TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone)
        cell.configure(
            weekday: symbols.indices.contains(weekdayIndex) ? symbols[weekdayIndex] : "",
            dayNumber: calendar.component(.day, from: day),
            fullDate: day,
            isToday: calendar.isDate(day, inSameDayAs: today),
            isSelected: calendar.isDate(day, inSameDayAs: selectedDay),
            hasActivity: hasActivity(day, dayKey),
            dayKey: dayKey,
            calendar: calendar
        )
    }
}

private final class WeekDayCell: UICollectionViewCell {
    static let reuseID = "WeekDayCell"

    private let weekdayLabel = UILabel()
    private let circleView = CircleBadgeView()
    private let numberLabel = UILabel()
    private let dotView = UIView()
    private var circleSize: Constraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true

        weekdayLabel.font = Theme.font(.caption2, weight: .medium)
        numberLabel.font = Theme.font(.callout, weight: .semibold, monospacedDigits: true)
        for label in [weekdayLabel, numberLabel] {
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .accessibilityMedium
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.72
        }

        circleView.layer.cornerCurve = .circular
        circleView.addSubview(numberLabel)
        numberLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.greaterThanOrEqualToSuperview().inset(2)
        }
        circleView.snp.makeConstraints { circleSize = $0.size.equalTo(34).constraint }

        dotView.layer.cornerRadius = 2.5
        dotView.snp.makeConstraints { $0.size.equalTo(5) }

        let stack = UIStackView(arrangedSubviews: [weekdayLabel, circleView, dotView])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        contentView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.lessThanOrEqualToSuperview()
        }

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: Self, _) in cell.updateCircle() }
        updateCircle()
    }

    private func updateCircle() {
        circleSize?.update(offset: traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 42 : 34)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateConfiguration(using state: UICellConfigurationState) {
        var background = UIBackgroundConfiguration.clear()
        if state.cellDropState == .targeted {
            background.backgroundColor = UIColor.tintColor.withAlphaComponent(0.18)
            background.cornerRadius = 12
        }
        backgroundConfiguration = background
    }

    func configure(
        weekday: String, dayNumber: Int, fullDate: Date, isToday: Bool,
        isSelected: Bool, hasActivity: Bool, dayKey: String, calendar: Calendar
    ) {
        weekdayLabel.text = weekday
        numberLabel.text = "\(dayNumber)"

        if isSelected, isToday {
            weekdayLabel.textColor = .tintColor; circleView.backgroundColor = .tintColor; numberLabel.textColor = .white
        } else if isSelected {
            weekdayLabel.textColor = .label; circleView.backgroundColor = .label; numberLabel.textColor = .systemBackground
        } else if isToday {
            weekdayLabel.textColor = .tintColor
            circleView.backgroundColor = UIColor.tintColor.withAlphaComponent(0.14)
            numberLabel.textColor = .tintColor
        } else {
            weekdayLabel.textColor = .secondaryLabel; circleView.backgroundColor = .clear; numberLabel.textColor = .label
        }

        dotView.alpha = hasActivity ? 1 : 0
        dotView.backgroundColor = isToday ? .tintColor : .tertiaryLabel

        accessibilityIdentifier = "home.week.day.\(dayKey)"
        let spoken = fullDate.formatted(Date.FormatStyle(calendar: calendar).month(.wide).day().weekday(.wide))
        accessibilityLabel = isToday ? "\(spoken), \(AppStrings.today)" : spoken
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

private final class CircleBadgeView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}
