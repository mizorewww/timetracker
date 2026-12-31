import SnapKit
import UIKit

/// Navigation bar title button built with `UIButton.Configuration` (title, subtitle, chevron).
final class DateTitleButton: PressableButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "home.dateTitle"
        accessibilityTraits = [.button, .header]
        accessibilityHint = AppStrings.localized("today.calendar.openHint")
        // The system's own titles in this place keep their size.
        maximumContentSizeCategory = .large
        showsLargeContentViewer = true
        addInteraction(UILargeContentViewerInteraction())
        snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(day: Date, today: Date, calendar: Calendar = .current) {
        let monthDayWeekday = day.formatted(
            Date.FormatStyle(calendar: calendar).month(.abbreviated).day().weekday(.abbreviated)
        )
        let monthDay = day.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day())
        // Short enough for a narrow phone, which shows the way back to today beside it.
        let primary: String
        let subtitle: String
        if calendar.isDate(day, inSameDayAs: today) {
            primary = AppStrings.today
            subtitle = monthDayWeekday
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  calendar.isDate(day, inSameDayAs: yesterday)
        {
            primary = monthDay
            subtitle = AppStrings.localized("today.date.yesterday")
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                  calendar.isDate(day, inSameDayAs: tomorrow)
        {
            primary = monthDay
            subtitle = AppStrings.localized("today.date.tomorrow")
        } else if calendar.component(.year, from: day) == calendar.component(.year, from: today) {
            primary = monthDay
            subtitle = day.formatted(Date.FormatStyle(calendar: calendar).weekday(.wide))
        } else {
            primary = monthDay
            let year = day.formatted(Date.FormatStyle(calendar: calendar).year())
            let weekday = day.formatted(Date.FormatStyle(calendar: calendar).weekday(.abbreviated))
            subtitle = "\(year) \(weekday)"
        }

        var config = UIButton.Configuration.plain()
        config.titleAlignment = .center
        // Round corners would cut off the first letter of the second line.
        config.cornerStyle = .fixed
        config.background.cornerRadius = 0
        config.titleLineBreakMode = .byTruncatingTail
        config.subtitleLineBreakMode = .byTruncatingTail
        config.titlePadding = 1
        config.imagePlacement = .trailing
        config.imagePadding = 3
        config.contentInsets = .init(top: 2, leading: 0, bottom: 2, trailing: 0)
        config.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        config.baseForegroundColor = .secondaryLabel
        config.attributedTitle = AttributedString(primary, attributes: AttributeContainer([
            .font: Theme.font(.headline, weight: .semibold),
            .foregroundColor: UIColor.label,
        ]))
        config.attributedSubtitle = AttributedString(subtitle, attributes: AttributeContainer([
            .font: Theme.font(.caption1),
            .foregroundColor: UIColor.secondaryLabel,
        ]))
        configuration = config
        accessibilityLabel = "\(primary), \(subtitle)"
        sizeToFit()
    }
}

/// System `UICalendarView` picker for jumping to any past or future day.
final class DayCalendarPickerViewController: UIViewController, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
    private let calendarView = UICalendarView()
    private let initialDay: Date
    private let hasActivity: (Date) -> Bool
    private let onSelectDay: (Date) -> Void

    init(selectedDay: Date, hasActivity: @escaping (Date) -> Bool, onSelectDay: @escaping (Date) -> Void) {
        initialDay = selectedDay
        self.hasActivity = hasActivity
        self.onSelectDay = onSelectDay
        super.init(nibName: nil, bundle: nil)
        title = AppStrings.localized("today.calendar.title")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        if Calendar.current.isDateInToday(initialDay) == false {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: AppStrings.today,
                primaryAction: UIAction { [weak self] _ in
                    self?.onSelectDay(Calendar.current.startOfDay(for: Date()))
                    self?.dismiss(animated: true)
                }
            )
        }
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )

        calendarView.calendar = .autoupdatingCurrent
        calendarView.locale = .autoupdatingCurrent
        calendarView.fontDesign = .rounded
        calendarView.delegate = self
        let selection = UICalendarSelectionSingleDate(delegate: self)
        let components = Calendar.current.dateComponents([.year, .month, .day], from: initialDay)
        selection.setSelected(components, animated: false)
        calendarView.selectionBehavior = selection
        calendarView.visibleDateComponents = components

        // A phone on its side is lower than a month.
        let scrollView = UIScrollView()
        view.addSubview(scrollView)
        scrollView.snp.makeConstraints { $0.edges.equalToSuperview() }
        scrollView.addSubview(calendarView)
        calendarView.snp.makeConstraints { make in
            make.verticalEdges.equalTo(scrollView.contentLayoutGuide).inset(8)
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(12)
        }
    }

    func calendarView(
        _ calendarView: UICalendarView,
        decorationFor dateComponents: DateComponents
    ) -> UICalendarView.Decoration? {
        guard let date = calendarView.calendar.date(from: dateComponents), hasActivity(date) else { return nil }
        return .default(color: .tertiaryLabel, size: .small)
    }

    func dateSelection(_: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
        guard let dateComponents, let date = Calendar.current.date(from: dateComponents) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onSelectDay(Calendar.current.startOfDay(for: date))
        dismiss(animated: true)
    }
}
