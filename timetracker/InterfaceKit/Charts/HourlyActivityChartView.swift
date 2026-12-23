import UIKit

/// Tracked time per hour of one day, stacked by task, with the day's largest
/// tasks named below.
final class HourlyActivityChartView: UIStackView {
    private let plot = HourlyActivityPlotView()
    private let legend = AdaptiveGridView()
    private var activity: [HourTaskActivity] = []

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        addArrangedSubview(plot)
        addArrangedSubview(legend)
        accessibilityContainerType = .semanticGroup
        accessibilityLabel = AppStrings.localized("analytics.hourDistribution.accessibility.chart")
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ activity: [HourTaskActivity]) {
        guard activity != self.activity else { return }
        self.activity = activity
        plot.activity = activity
        var tasks: [UUID: (slice: HourTaskSlice, seconds: Int)] = [:]
        for slice in activity.flatMap(\.slices) {
            tasks[slice.taskID, default: (slice, 0)].seconds += slice.seconds
        }
        let largest = tasks.values.sorted { lhs, rhs in
            lhs.seconds == rhs.seconds ? lhs.slice.taskID < rhs.slice.taskID : lhs.seconds > rhs.seconds
        }
        legend.items = largest.prefix(6).map { task in
            ChartLegendItemView(color: UIColor(hex: task.slice.colorHex) ?? .systemBlue, title: task.slice.title)
        }
    }
}

private final class HourlyActivityPlotView: UIView {
    private static let minimumUpperBoundSeconds = 3600

    var activity: [HourTaskActivity] = [] {
        didSet {
            setNeedsLayout()
            setNeedsDisplay()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        semanticContentAttribute = .forceLeftToRight
        heightAnchor.constraint(equalToConstant: 176).isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var axisHeight: CGFloat {
        UIFont.preferredFont(forTextStyle: .caption1).lineHeight + 6
    }

    private func column(_ hour: Int) -> CGRect {
        let width = bounds.width / 24
        return CGRect(x: CGFloat(hour) * width, y: 0, width: width, height: max(0, bounds.height - axisHeight))
            .insetBy(dx: width * 0.11, dy: 0)
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let upperBound = max(Self.minimumUpperBoundSeconds, activity.map(\.totalSeconds).max() ?? 0)
        for point in activity {
            let column = column(point.hour)
            context.fillRounded(column, radius: 4, color: UIColor.secondaryLabel.withAlphaComponent(0.12))
            var bottom = column.maxY
            for slice in point.slices where slice.seconds > 0 {
                let height = column.height * CGFloat(slice.seconds) / CGFloat(upperBound)
                context.fillRounded(
                    CGRect(x: column.minX, y: bottom - height, width: column.width, height: height),
                    radius: 3,
                    color: UIColor(hex: slice.colorHex) ?? .systemBlue
                )
                bottom -= height
            }
        }

        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let font = Theme.font(.caption1, monospacedDigits: true)
        for hour in isAccessibilitySize ? [0, 12, 24] : [0, 6, 12, 18, 24] {
            let text = ChartText(
                AnalyticsHourLabelFormatter.string(for: hour, calendar: .current, locale: .current),
                font: font,
                color: .secondaryLabel
            )
            let center = bounds.width * CGFloat(hour) / 24
            let x = min(max(0, center - text.size.width / 2), bounds.width - text.size.width)
            text.string.draw(at: CGPoint(x: x, y: bounds.height - text.size.height))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        accessibilityElements = activity.filter { $0.totalSeconds > 0 }.map { point in
            let hour = AnalyticsHourLabelFormatter.string(for: point.hour, calendar: .current, locale: .current)
            let tasks = point.slices.filter { $0.seconds > 0 }.map { slice in
                String.localizedStringWithFormat(
                    AppStrings.localized("analytics.hourDistribution.accessibility.task"),
                    slice.title,
                    DurationFormatter.compact(slice.seconds)
                )
            }
            return chartElement(
                label: String.localizedStringWithFormat(
                    AppStrings.localized("analytics.hourDistribution.accessibility.hour"), hour
                ),
                value: tasks.joined(separator: ", "),
                frame: column(point.hour)
            )
        }
    }
}

enum AnalyticsHourLabelFormatter {
    static func string(for hour: Int, calendar: Calendar, locale: Locale) -> String {
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        components.year = 2001
        components.month = 1
        components.day = hour >= 24 ? 2 : 1
        components.hour = hour % 24

        guard let date = calendar.date(from: components) else {
            return hour.formatted(.number.locale(locale).grouping(.never))
        }
        return date.formatted(
            Date.FormatStyle(
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone
            )
            .hour(.defaultDigits(amPM: .abbreviated))
        )
    }
}
