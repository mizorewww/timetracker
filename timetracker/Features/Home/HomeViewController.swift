import SnapKit
import UIKit

/// Shell of the Today tab: date title + 7-day week strip + `DayPageViewController`
/// or `DayTimelineViewController`, side by side in wide windows.
final class HomeViewController: UIViewController {
    private static let maximumWidth: CGFloat = 1400

    private let context: SceneContext
    private let dateTitleButton = DateTitleButton()
    private let weekStrip = WeekStripViewController()
    private let dayPage: DayPageViewController
    private let timeline: DayTimelineViewController
    private let body = UIView()
    private let modeControl = UISegmentedControl()
    private let columns = UIStackView()
    private let settingsItem: UIBarButtonItem
    private lazy var todayItem = UIBarButtonItem(
        title: AppStrings.today,
        primaryAction: UIAction { [weak self] _ in self?.selectDay(Date()) }
    )

    private lazy var modeItem = UIBarButtonItem(customView: modeControl)

    private var selectedDay = Calendar.current.startOfDay(for: Date())
    private var lastObservedToday = Calendar.current.startOfDay(for: Date())
    private var isRecordsExpanded = false
    private var seenReturnsToStart = 0
    private var isWriting = false
    private var pageTopWithoutWeek: Constraint?
    /// How far the page scrolled to keep its text in place when the week went.
    private var scrolledForWeek: CGFloat = 0

    private var store: TimeTrackerStore { context.store }
    /// Turns the page at midnight.
    private lazy var clock = PageClock { [weak self] in self?.setNeedsUpdateProperties() }

    /// The visible child page that should host bottom undo notices, or nil when
    /// wide layout centers notices on `HomeViewController` itself.
    var activeToastHost: UIViewController? {
        if dayPage.bottomBar != nil { return dayPage }
        guard !isWide else { return nil }
        return modeControl.selectedSegmentIndex == 1 ? timeline : dayPage
    }

    init(context: SceneContext) {
        self.context = context
        dayPage = DayPageViewController(context: context)
        timeline = DayTimelineViewController(context: context)
        settingsItem = UIBarButtonItem(
            title: AppStrings.settings,
            image: UIImage(systemName: "gearshape"),
            primaryAction: UIAction { _ in context.presentationRouter.present(.settings(nil)) }
        )
        settingsItem.accessibilityIdentifier = "settings.open"
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.today
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        dateTitleButton.addAction(UIAction { [weak self] _ in self?.presentCalendarPicker() }, for: .primaryActionTriggered)
        navigationItem.titleView = dateTitleButton
        todayItem.accessibilityIdentifier = "home.jumpToToday"

        weekStrip.onSelectDay = { [weak self] in self?.selectDay($0) }
        dayPage.onEditingChange = { [weak self] in
            self?.isWriting = $0
            // This comes from within a layout.
            DispatchQueue.main.async { self?.updateWeekStrip() }
        }
        dayPage.onToggleRecords = { [weak self] in self?.toggleRecordsExpanded() }
        weekStrip.canDrop = { [weak self] in self?.timeline.canAcceptDayDrop($0) ?? false }
        weekStrip.onDrop = { [weak self] in self?.timeline.acceptDayDrop($0, on: $1) }
        timeline.onSelectDay = { [weak self] in self?.selectDay($0) }
        for (symbol, title) in [
            ("list.bullet.rectangle", "today.mode.diary"), ("calendar.day.timeline.left", "today.mode.timeline"),
        ] {
            let image = UIImage(systemName: symbol)
            image?.accessibilityLabel = AppStrings.localized(title)
            modeControl.insertSegment(with: image, at: modeControl.numberOfSegments, animated: false)
        }
        modeControl.selectedSegmentIndex = 0
        modeControl.accessibilityIdentifier = "home.modeSwitch"
        modeControl.addAction(UIAction { [weak self] _ in
            self?.view.endEditing(true)
            self?.dayPage.settle()
            self?.showMode()
        }, for: .valueChanged)

        let mainColumn = UIView()
        mainColumn.backgroundColor = .systemBackground
        addChild(weekStrip)
        mainColumn.addSubview(weekStrip.view)
        weekStrip.didMove(toParent: self)
        mainColumn.addSubview(body)
        for page in [dayPage, timeline] {
            addChild(page)
            body.addSubview(page.view)
            page.didMove(toParent: self)
            page.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        }

        weekStrip.view.snp.makeConstraints { make in
            // Not below a sidebar.
            make.top.horizontalEdges.equalTo(mainColumn.safeAreaLayoutGuide)
        }
        body.snp.makeConstraints { make in
            make.top.equalTo(weekStrip.view.snp.bottom).priority(.high)
            pageTopWithoutWeek = make.top.equalTo(mainColumn.safeAreaLayoutGuide).constraint
            make.horizontalEdges.bottom.equalToSuperview()
        }

        pageTopWithoutWeek?.deactivate()
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (controller: Self, _) in controller.updateWeekStrip() }

        columns.isLayoutMarginsRelativeArrangement = true
        columns.insetsLayoutMarginsFromSafeArea = false
        columns.addArrangedSubview(mainColumn)
        columns.pin(to: view)

        // Connect only the bottom scroll edge so the tab bar uses the system edge effect
        // while the top stays anchored to the pinned week strip.
        dayPage.collectionView.topEdgeEffect.isHidden = true
        timeline.collectionView.bottomEdgeEffect.style = .hard
        setContentScrollView(nil, for: .top)
        showMode()
    }

    private var isWide: Bool { timeline.view.superview === columns }

    private func showMode() {
        let showsTimeline = !isWide && modeControl.selectedSegmentIndex == 1
        dayPage.view.isHidden = showsTimeline
        timeline.view.isHidden = !isWide && !showsTimeline
        setContentScrollView(showsTimeline ? timeline.collectionView : dayPage.collectionView, for: .bottom)
        updateWeekStrip()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
        setNeedsUpdateProperties()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateNavigationItems()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        let hasRoom = width >= 850 && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let margin = hasRoom ? max(0, (width - Self.maximumWidth) / 2) : 0
        columns.directionalLayoutMargins = .init(
            top: 0, leading: margin == 0 ? 0 : view.safeAreaInsets.left + margin, bottom: 0, trailing: margin
        )
        guard hasRoom != isWide else { return }
        updateBar(isShared: hasRoom)
        if hasRoom {
            // It is inside of the columns already, where a stack view leaves it in its place.
            timeline.view.removeFromSuperview()
            columns.addArrangedSubview(timeline.view)
            timeline.view.snp.remakeConstraints {
                $0.width.equalTo(view.safeAreaLayoutGuide).multipliedBy(0.44).priority(.high)
                $0.width.lessThanOrEqualTo(Self.maximumWidth * 0.44)
            }
        } else {
            body.addSubview(timeline.view)
            timeline.view.snp.remakeConstraints { $0.edges.equalToSuperview() }
        }
        showMode()
        updateNavigationItems()
        setNeedsUpdateProperties()
    }

    override func updateProperties() {
        super.updateProperties()
        clock.refresh(isLive: false)
        let now = clock.now, calendar = Calendar.current
        let actualToday = calendar.startOfDay(for: now)
        if actualToday != lastObservedToday {
            let wasToday = calendar.isDate(selectedDay, inSameDayAs: lastObservedToday)
            lastObservedToday = actualToday
            if wasToday { selectedDay = actualToday }
        }

        let returns = store.returnsToStart[.today, default: 0]
        if returns != seenReturnsToStart {
            seenReturnsToStart = returns
            if !calendar.isDate(selectedDay, inSameDayAs: actualToday) { selectDay(actualToday); return }
            dayPage.scrollToTop()
        }

        dateTitleButton.configure(day: selectedDay, today: actualToday, calendar: calendar)
        updateNavigationItems()

        _ = store.pageLinesRevision
        _ = store.analyticsRevision
        _ = store.taskReadModelRevision

        weekStrip.configure(.init(selected: selectedDay, today: actualToday, calendar: calendar) { [weak self] day in
            self?.dots(on: day, calendar: calendar, now: now) ?? []
        })

        context.presentationRouter.shownDay = selectedDay
        dayPage.show(selectedDay)
        dayPage.isRecordsExpanded = isRecordsExpanded

        timeline.day = selectedDay
    }

    /// A gray dot stands for a day with only text or records.
    private func dots(on day: Date, calendar: Calendar, now: Date) -> [UIColor] {
        let planned = store.scheduledPageLines(overlapping: TimelineDateMath.dayInterval(for: day, calendar: calendar))
            + store.unscheduledTaskLines(forDayKey: TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone))
        guard planned.isEmpty else { return planned.map { TimelineLinePresentation(line: $0, store: store).accentColor } }
        return hasActivity(on: day, calendar: calendar, now: now) ? [.tertiaryLabel] : []
    }

    private func hasActivity(on day: Date, calendar: Calendar = .current, now: Date = Date()) -> Bool {
        let key = TaskRecurrenceDayKey.value(for: day, timeZone: calendar.timeZone)
        if store.hasPageActivity(forDayKey: key) { return true }
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
        return !store.scheduledPageLines(overlapping: interval).isEmpty
            || !store.visibleSegments(overlapping: interval, now: now).isEmpty
    }

    func handleRetapTodayTab() {
        let today = Calendar.current.startOfDay(for: Date())
        if !Calendar.current.isDate(selectedDay, inSameDayAs: today) { selectDay(today) } else { dayPage.scrollToTop() }
    }

    private func selectDay(_ date: Date) {
        let target = Calendar.current.startOfDay(for: date)
        guard !Calendar.current.isDate(target, inSameDayAs: selectedDay) else { return }
        selectedDay = target
        isRecordsExpanded = false
        setNeedsUpdateProperties()
    }

    private func toggleRecordsExpanded() {
        isRecordsExpanded.toggle()
        setNeedsUpdateProperties()
        guard isRecordsExpanded else { return }
        updatePropertiesIfNeeded()
        // What just opened may lie behind the bars.
        dayPage.scrollToSection("records")
    }

    /// On a phone held sideways there is room for the week or for what is below it,
    /// be it the text above a keyboard or the timeline.
    private func updateWeekStrip() {
        let hides = traitCollection.verticalSizeClass == .compact && (isWriting || dayPage.view.isHidden)
        guard hides != weekStrip.view.isHidden else { return }
        let list = dayPage.collectionView
        weekStrip.view.isHidden = hides
        pageTopWithoutWeek?.isActive = hides
        view.layoutIfNeeded()
        // The text stays where it is on the screen.
        let old = list.contentOffset.y
        let wanted = hides ? old - weekStrip.view.bounds.height : old + scrolledForWeek
        list.contentOffset.y = max(-list.adjustedContentInset.top, wanted)
        scrolledForWeek = hides ? old - list.contentOffset.y : 0
    }

    private func updateNavigationItems() {
        let isToday = Calendar.current.isDateInToday(selectedDay)
        let isPhone = splitViewController == nil
        navigationItem.leftBarButtonItem = isPhone && !isToday ? todayItem : nil
        let trailing = isPhone ? settingsItem : (isToday ? nil : todayItem)
        let mode = isWide ? nil : modeItem
        navigationItem.rightBarButtonItems = [trailing, trailing != nil && mode != nil ? .fixedSpace(0) : nil, mode].compactMap(\.self)
    }

    private func presentCalendarPicker() {
        view.endEditing(true)
        dayPage.settle()
        let nav = UINavigationController(
            rootViewController: DayCalendarPickerViewController(
                selectedDay: selectedDay,
                hasActivity: { [weak self] in self?.hasActivity(on: $0) ?? false }
            ) { [weak self] in self?.selectDay($0) }
        )
        if splitViewController != nil || traitCollection.horizontalSizeClass == .regular {
            nav.modalPresentationStyle = .popover
            nav.preferredContentSize = CGSize(width: 360, height: 560)
            nav.popoverPresentationController?.sourceItem = dateTitleButton
        } else {
            nav.modalPresentationStyle = .pageSheet
            nav.sheetPresentationController?.detents = [.custom { min(620, $0.maximumDetentValue) }, .large()]
            nav.sheetPresentationController?.showsGrabberForTouch()
        }
        present(nav, animated: true)
    }

    private func updateBar(isShared: Bool) {
        timeline.collectionView.topEdgeEffect.isHidden = isShared
        guard isShared else {
            navigationItem.standardAppearance = nil
            navigationItem.scrollEdgeAppearance = nil
            return
        }
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = .systemBackground
        navigationItem.standardAppearance = bar
        let resting = bar.copy()
        resting.shadowColor = .clear
        navigationItem.scrollEdgeAppearance = resting
    }
}
