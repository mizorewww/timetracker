import UIKit

extension ActivityHeatmapIntensity {
    /// This level's shade of a task color.
    func color(hex: String) -> UIColor {
        let base = UIColor(hex: hex) ?? .systemBlue
        return UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            let alpha: CGFloat = switch self {
            case .none: isHighContrast ? (isDark ? 0.30 : 0.20) : (isDark ? 0.18 : 0.11)
            case .low: isDark ? 0.42 : 0.32
            case .medium: isDark ? 0.60 : 0.50
            case .high: isDark ? 0.78 : 0.72
            case .maximum: 1
            }
            guard self != .none else { return UIColor.systemGray.withAlphaComponent(alpha) }
            return base.resolvedColor(with: traits).withAlphaComponent(min(1, alpha + (isHighContrast ? 0.10 : 0)))
        }
    }
}

/// The five shades of a heatmap in one row.
final class ActivityHeatmapPaletteView: UIStackView {
    init() {
        super.init(frame: .zero)
        spacing = 3
        isAccessibilityElement = true
        accessibilityLabel = AppStrings.localized("home.heatmap.palette.accessibilityLabel")
        for _ in ActivityHeatmapIntensity.allCases {
            let swatch = UIView()
            swatch.layer.cornerRadius = 2
            swatch.widthAnchor.constraint(equalToConstant: 9).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 9).isActive = true
            addArrangedSubview(swatch)
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(colorHex: String) {
        accessibilityValue = TaskColorPalette.accessibilityName(for: colorHex)
        for (swatch, intensity) in zip(arrangedSubviews, ActivityHeatmapIntensity.allCases) {
            swatch.backgroundColor = intensity.color(hex: colorHex)
        }
    }
}

/// Weeks of daily activity, newest at the trailing end. Weekday labels stay in
/// place while the weeks scroll.
final class ActivityHeatmapGridView: WidthSizedView {
    private let scrollView = UIScrollView()
    private let canvas = ActivityHeatmapCanvasView()
    private let weekdays = ActivityHeatmapWeekdaysView()
    private var snapshot: TaskActivityHeatmapSnapshot?
    private var showsNewestOnLayout = true
    private var hasRevealed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Time runs left to right; labels line up with cells of a fixed size.
        semanticContentAttribute = .forceLeftToRight
        maximumContentSizeCategory = .extraExtraExtraLarge
        scrollView.semanticContentAttribute = .forceLeftToRight
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.addSubview(canvas)
        addSubview(weekdays)
        addSubview(scrollView)
        canvas.isAccessibilityElement = true
    }

    func configure(_ snapshot: TaskActivityHeatmapSnapshot, accessibilitySummary: String) {
        canvas.accessibilityValue = accessibilitySummary
        guard snapshot != self.snapshot else { return }
        if snapshot.taskID != self.snapshot?.taskID || snapshot.interval.start != self.snapshot?.interval.start {
            showsNewestOnLayout = true
        }
        self.snapshot = snapshot
        scrollView.accessibilityIdentifier = "home.heatmap.scroller.\(snapshot.taskID.uuidString)"
        canvas.accessibilityLabel = String.localizedStringWithFormat(
            AppStrings.localized("home.heatmap.chart.accessibilityLabel"), snapshot.title
        )
        canvas.accessibilityIdentifier = "home.heatmap.chart.\(snapshot.taskID.uuidString)"
        canvas.snapshot = snapshot
        weekdays.dates = snapshot.weeks.first?.days.map(\.date) ?? []
        sizeDidChange()
    }

    private func policy(width: CGFloat) -> ActivityHeatmapLayoutPolicy {
        ActivityHeatmapLayoutPolicy(availableWidth: width, weekCount: snapshot?.weeks.count ?? 1)
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        policy(width: width).chartHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let policy = policy(width: bounds.width)
        let gutter = ActivityHeatmapLayoutPolicy.horizontalAxisReserve
        let size = CGSize(width: policy.chartWidth - gutter, height: policy.chartHeight)
        weekdays.frame = CGRect(x: 0, y: 0, width: gutter, height: size.height)
        weekdays.policy = policy
        canvas.policy = policy
        canvas.frame = CGRect(origin: .zero, size: size)
        let isAtNewest = scrollView.contentOffset.x >= scrollView.contentSize.width - scrollView.bounds.width - 1
        scrollView.frame = CGRect(x: gutter, y: 0, width: max(0, bounds.width - gutter), height: size.height)
        scrollView.contentSize = size
        scrollView.isScrollEnabled = size.width > scrollView.bounds.width + 0.5
        if showsNewestOnLayout || isAtNewest, bounds.width > 0, scrollView.isTracking == false {
            scrollView.contentOffset.x = max(0, size.width - scrollView.bounds.width)
            showsNewestOnLayout = false
        }
        revealIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    /// Cells warm up from empty the first time the grid appears.
    private func revealIfNeeded() {
        guard hasRevealed == false, window != nil, snapshot != nil else { return }
        hasRevealed = true
        guard UIAccessibility.isReduceMotionEnabled == false else {
            canvas.isRevealed = true
            return
        }
        canvas.layer.displayIfNeeded()
        UIView.transition(with: canvas, duration: 0.6, options: [.transitionCrossDissolve, .allowUserInteraction]) {
            self.canvas.isRevealed = true
            self.canvas.layer.displayIfNeeded()
        }
    }
}

private final class ActivityHeatmapCanvasView: UIView {
    var snapshot: TaskActivityHeatmapSnapshot? {
        didSet { setNeedsDisplay() }
    }

    var policy = ActivityHeatmapLayoutPolicy(availableWidth: 0, weekCount: 1) {
        didSet { if policy != oldValue { setNeedsDisplay() } }
    }

    var isRevealed = false {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_: CGRect) {
        guard let snapshot, let context = UIGraphicsGetCurrentContext() else { return }
        let size = policy.cellSize
        let step = size + policy.cellSpacing
        let top = ActivityHeatmapLayoutPolicy.verticalAxisReserve
        let colors = ActivityHeatmapIntensity.allCases.map { $0.color(hex: snapshot.colorHex) }
        for (column, week) in snapshot.weeks.enumerated() {
            for (row, day) in week.days.enumerated() where day.isFuture == false {
                let cell = CGRect(x: CGFloat(column) * step, y: top + CGFloat(row) * step, width: size, height: size)
                context.fillRounded(cell, radius: 2, color: colors[isRevealed ? day.intensity.rawValue : 0])
                guard day.isToday else { continue }
                context.setStrokeColor(UIColor.label.withAlphaComponent(0.72).cgColor)
                context.setLineWidth(1)
                context.addPath(UIBezierPath(roundedRect: cell.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2).cgPath)
                context.strokePath()
            }
        }
        drawMonths(snapshot, step: step)
    }

    /// Each month is named above the first week that is mostly in it.
    private func drawMonths(_ snapshot: TaskActivityHeatmapSnapshot, step: CGFloat) {
        let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
        var previousMonth: DateComponents?
        var occupied = -CGFloat.infinity
        for (column, week) in snapshot.weeks.enumerated() {
            guard let anchor = week.days.dropFirst(3).first?.date else { continue }
            let month = Calendar.current.dateComponents([.era, .year, .month], from: anchor)
            guard month != previousMonth else { continue }
            previousMonth = month
            let x = CGFloat(column) * step
            guard x >= occupied + 6 else { continue }
            let text = ChartText(
                anchor.formatted(.dateTime.month(.abbreviated)), font: font, color: .secondaryLabel
            )
            guard x + text.size.width <= bounds.width + 1 else { continue }
            occupied = x + text.size.width
            text.string.draw(at: CGPoint(
                x: x, y: ActivityHeatmapLayoutPolicy.verticalAxisReserve - text.size.height - 4
            ))
        }
    }
}

private final class ActivityHeatmapWeekdaysView: UIView {
    var dates: [Date] = [] {
        didSet { setNeedsDisplay() }
    }

    var policy = ActivityHeatmapLayoutPolicy(availableWidth: 0, weekCount: 1) {
        didSet { if policy != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_: CGRect) {
        let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
        let step = policy.cellSize + policy.cellSpacing
        let rows = Array(dates.enumerated()).filter { $0.offset.isMultiple(of: 2) }
        func texts(_ style: Date.FormatStyle.Symbol.Weekday) -> [ChartText] {
            rows.map { ChartText($0.element.formatted(.dateTime.weekday(style)), font: font, color: .secondaryLabel) }
        }
        let names = texts(.abbreviated)
        let fits = names.allSatisfy { $0.size.width <= bounds.width - 4 }
        for (row, text) in zip(rows, fits ? names : texts(.narrow)) {
            let midY = ActivityHeatmapLayoutPolicy.verticalAxisReserve + CGFloat(row.offset) * step + policy.cellSize / 2
            text.string.draw(at: CGPoint(x: 0, y: midY - text.size.height / 2))
        }
    }
}
