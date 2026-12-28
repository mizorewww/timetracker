import SnapKit
import UIKit

/// Navigation bar title button showing the selected day's primary title
/// ("今天" / "昨天" / "明天" / date) and subtitle ("12 月 29 日 周二"),
/// tapping it opens the system `UICalendarView` picker.
final class DateTitleButton: PressableButton {
    private let stack = UIStackView()
    private let titleRow = UIStackView()
    private let titleTextLabel = UILabel()
    private let chevronView = UIImageView()
    private let subtitleTextLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "home.dateTitle"
        accessibilityTraits = [.button, .header]
        accessibilityHint = AppStrings.localized("today.calendar.openHint")

        titleTextLabel.font = Theme.font(.headline, weight: .semibold)
        titleTextLabel.textColor = .label
        titleTextLabel.adjustsFontForContentSizeCategory = true
        titleTextLabel.maximumContentSizeCategory = .accessibilityMedium
        titleTextLabel.lineBreakMode = .byTruncatingTail

        chevronView.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        chevronView.tintColor = .secondaryLabel
        chevronView.setContentHuggingPriority(.required, for: .horizontal)
        chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 4
        titleRow.isUserInteractionEnabled = false
        titleRow.addArrangedSubview(titleTextLabel)
        titleRow.addArrangedSubview(chevronView)

        subtitleTextLabel.font = Theme.font(.caption1, weight: .regular)
        subtitleTextLabel.textColor = .secondaryLabel
        subtitleTextLabel.adjustsFontForContentSizeCategory = true
        subtitleTextLabel.maximumContentSizeCategory = .accessibilityMedium
        subtitleTextLabel.lineBreakMode = .byTruncatingTail

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 1
        stack.isUserInteractionEnabled = false
        stack.addArrangedSubview(titleRow)
        stack.addArrangedSubview(subtitleTextLabel)

        addSubview(stack)
        stack.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.horizontalEdges.greaterThanOrEqualToSuperview().inset(8)
            make.verticalEdges.greaterThanOrEqualToSuperview().inset(2)
        }
        snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
            make.width.greaterThanOrEqualTo(120)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(day: Date, today: Date, calendar: Calendar = .current) {
        let primary: String
        let subtitle: String
        let monthDayWeekday = day.formatted(
            Date.FormatStyle(calendar: calendar)
                .month(.abbreviated)
                .day()
                .weekday(.abbreviated)
        )
        if calendar.isDate(day, inSameDayAs: today) {
            primary = AppStrings.localized("today.date.today")
            subtitle = monthDayWeekday
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  calendar.isDate(day, inSameDayAs: yesterday)
        {
            primary = AppStrings.localized("today.date.yesterday")
            subtitle = monthDayWeekday
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                  calendar.isDate(day, inSameDayAs: tomorrow)
        {
            primary = AppStrings.localized("today.date.tomorrow")
            subtitle = monthDayWeekday
        } else if calendar.component(.year, from: day) == calendar.component(.year, from: today) {
            primary = day.formatted(Date.FormatStyle(calendar: calendar).month(.abbreviated).day())
            subtitle = day.formatted(Date.FormatStyle(calendar: calendar).weekday(.wide))
        } else {
            primary = day.formatted(Date.FormatStyle(calendar: calendar).year().month(.abbreviated).day())
            subtitle = day.formatted(Date.FormatStyle(calendar: calendar).weekday(.wide))
        }

        titleTextLabel.text = primary
        subtitleTextLabel.text = subtitle
        accessibilityLabel = "\(primary), \(subtitle)"
        invalidateIntrinsicContentSize()
    }
}

/// System `UICalendarView` picker for jumping to any past or future day.
final class DayCalendarPickerViewController: UIViewController, UICalendarSelectionSingleDateDelegate {
    private let calendarView = UICalendarView()
    private let initialDay: Date
    private let onSelectDay: (Date) -> Void

    init(selectedDay: Date, onSelectDay: @escaping (Date) -> Void) {
        initialDay = selectedDay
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
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: AppStrings.localized("today.date.today"),
                primaryAction: UIAction { [weak self] _ in
                    guard let self else { return }
                    let today = Calendar.current.startOfDay(for: Date())
                    onSelectDay(today)
                    dismiss(animated: true)
                }
            )
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )

        calendarView.calendar = .autoupdatingCurrent
        calendarView.locale = .autoupdatingCurrent
        calendarView.fontDesign = .rounded
        let selection = UICalendarSelectionSingleDate(delegate: self)
        let components = Calendar.current.dateComponents([.year, .month, .day], from: initialDay)
        selection.setSelected(components, animated: false)
        calendarView.selectionBehavior = selection
        calendarView.visibleDateComponents = components

        view.addSubview(calendarView)
        calendarView.snp.makeConstraints { make in
            make.top.equalTo(view.safeAreaLayoutGuide).offset(8)
            make.horizontalEdges.equalTo(view.safeAreaLayoutGuide).inset(12)
            make.bottom.lessThanOrEqualTo(view.safeAreaLayoutGuide).inset(12)
        }
    }

    func dateSelection(_: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
        guard let dateComponents, let date = Calendar.current.date(from: dateComponents) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onSelectDay(Calendar.current.startOfDay(for: date))
        dismiss(animated: true)
    }
}
