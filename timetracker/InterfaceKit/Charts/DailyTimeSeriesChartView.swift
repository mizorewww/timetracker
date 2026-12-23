import UIKit

/// Gross and wall time per day, with a legend when both are shown. The marks
/// grow from the baseline the first time the chart appears.
final class DailyTimeSeriesChartView: UIStackView {
    private let plot = DailyTimeSeriesPlotView()
    private let legend = AdaptiveGridView()
    private lazy var plotHeight = plot.heightAnchor.constraint(equalToConstant: 0)
    private var mode: DailyTimeSeriesChartMode?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        addArrangedSubview(plot)
        addArrangedSubview(legend)
        plotHeight.isActive = true
        accessibilityContainerType = .semanticGroup
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `height` is the plot with its axes; the legend adds its own.
    func configure(
        points: [DailyAnalyticsPoint],
        mode: DailyTimeSeriesChartMode,
        height: CGFloat,
        accessibilityTitle: String,
        accessibilitySummary: String? = nil
    ) {
        plotHeight.constant = height
        accessibilityLabel = accessibilityTitle
        accessibilityValue = accessibilitySummary
        plot.configure(points: points, mode: mode)
        guard mode != self.mode else { return }
        self.mode = mode
        let gross = ChartLegendItemView(color: Theme.grossTime, title: AppStrings.grossTime)
        let wall = ChartLegendItemView(color: Theme.wallTime, title: AppStrings.wallTime)
        legend.items = switch mode {
        case .grossBars: []
        case .grossAndWallBars: [gross, wall]
        case .wallBarsAndGrossLine: [wall, gross]
        }
        legend.isHidden = mode == .grossBars
    }
}

/// Draws the axes; the marks are layers above them so they can grow.
private final class DailyTimeSeriesPlotView: UIView {
    private struct Geometry {
        var area: CGRect
        var ticks: [(seconds: Int, text: ChartText)]
        var dayWidth: CGFloat
        var labelHeight: CGFloat
        var maximumSeconds: CGFloat

        func midX(_ index: Int) -> CGFloat {
            area.minX + (CGFloat(index) + 0.5) * dayWidth
        }

        func y(_ seconds: Int) -> CGFloat {
            area.maxY - area.height * CGFloat(seconds) / maximumSeconds
        }
    }

    private var points: [DailyAnalyticsPoint] = []
    private var mode = DailyTimeSeriesChartMode.grossBars
    private let marks = CALayer()
    private let grossLayer = CAShapeLayer()
    private let wallLayer = CAShapeLayer()
    private let lineLayer = CAShapeLayer()
    private var hasRevealed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        semanticContentAttribute = .forceLeftToRight
        marks.anchorPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(marks)
        lineLayer.fillColor = nil
        lineLayer.lineWidth = 2
        lineLayer.lineJoin = .round
        for layer in [wallLayer, lineLayer, grossLayer] { marks.addSublayer(layer) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(points: [DailyAnalyticsPoint], mode: DailyTimeSeriesChartMode) {
        self.points = points
        self.mode = mode
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func geometry() -> Geometry {
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        let maximum = points.map { mode == .grossBars ? $0.grossSeconds : max($0.grossSeconds, $0.wallSeconds) }.max() ?? 0
        let ticks = DailyTimeSeriesYAxisPolicy.tickSeconds(maximumSeconds: maximum).map { seconds in
            (seconds, ChartText(DurationFormatter.chartAxis(seconds), font: font, color: .secondaryLabel))
        }
        let labelHeight = font.lineHeight.rounded(.up)
        let axisWidth = (ticks.map(\.1.size.width).max() ?? 0) + 6
        let area = CGRect(
            x: 0,
            y: labelHeight / 2,
            width: max(0, bounds.width - axisWidth),
            height: max(0, bounds.height - labelHeight * 1.5 - 4)
        )
        return Geometry(
            area: area,
            ticks: ticks,
            dayWidth: area.width / CGFloat(max(1, points.count)),
            labelHeight: labelHeight,
            maximumSeconds: CGFloat(ticks.last?.0 ?? 1)
        )
    }

    // MARK: - Marks

    override func layoutSubviews() {
        super.layoutSubviews()
        let geometry = geometry()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marks.bounds = CGRect(origin: .zero, size: CGSize(width: bounds.width, height: geometry.area.maxY))
        marks.position = CGPoint(x: bounds.midX, y: geometry.area.maxY)
        let gross = Theme.grossTime.resolvedColor(with: traitCollection).cgColor
        wallLayer.fillColor = Theme.wallTime.resolvedColor(with: traitCollection).cgColor
        grossLayer.fillColor = gross
        lineLayer.strokeColor = gross

        let wide = min(geometry.dayWidth * 0.62, 48)
        let narrow = min(geometry.dayWidth * 0.38, 30)
        switch mode {
        case .grossBars:
            grossLayer.path = bars(\.grossSeconds, geometry, width: wide, offset: -wide / 2)
            wallLayer.path = nil
            lineLayer.path = nil
        case .grossAndWallBars:
            grossLayer.path = bars(\.grossSeconds, geometry, width: narrow, offset: -narrow)
            wallLayer.path = bars(\.wallSeconds, geometry, width: narrow, offset: 0)
            lineLayer.path = nil
        case .wallBarsAndGrossLine:
            wallLayer.path = bars(\.wallSeconds, geometry, width: wide, offset: -wide / 2)
            let positions = points.indices.map { index in
                CGPoint(x: geometry.midX(index), y: geometry.y(points[index].grossSeconds))
            }
            let line = CGMutablePath()
            line.addLines(between: positions)
            lineLayer.path = line
            let radius = min(4, geometry.dayWidth * 0.3)
            let dots = CGMutablePath()
            for position in positions {
                dots.addEllipse(in: CGRect(
                    x: position.x - radius, y: position.y - radius, width: 2 * radius, height: 2 * radius
                ))
            }
            grossLayer.path = dots
        }
        CATransaction.commit()
        updateAccessibilityElements(geometry)
        revealIfNeeded()
    }

    private func bars(
        _ seconds: KeyPath<DailyAnalyticsPoint, Int>,
        _ geometry: Geometry,
        width: CGFloat,
        offset: CGFloat
    ) -> CGPath {
        let path = CGMutablePath()
        for (index, point) in points.enumerated() where point[keyPath: seconds] > 0 {
            let top = min(geometry.y(point[keyPath: seconds]), geometry.area.maxY - 1)
            let frame = CGRect(
                x: geometry.midX(index) + offset, y: top, width: width, height: geometry.area.maxY - top
            )
            let radius = min(3, frame.width / 2, frame.height / 2)
            path.addPath(UIBezierPath(
                roundedRect: frame,
                byRoundingCorners: [.topLeft, .topRight],
                cornerRadii: CGSize(width: radius, height: radius)
            ).cgPath)
        }
        return path
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    private func revealIfNeeded() {
        guard hasRevealed == false, window != nil, points.isEmpty == false, bounds.width > 0 else { return }
        hasRevealed = true
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        let growth = CABasicAnimation(keyPath: "transform.scale.y")
        growth.fromValue = 0
        growth.duration = 0.6
        growth.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        marks.add(growth, forKey: "reveal")
    }

    // MARK: - Axes

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let geometry = geometry()
        context.setLineWidth(1 / traitCollection.displayScale)
        context.setStrokeColor(UIColor.separator.cgColor)
        for tick in geometry.ticks {
            let y = geometry.y(tick.seconds)
            context.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: geometry.area.maxX, y: y)])
            tick.text.string.draw(at: CGPoint(x: geometry.area.maxX + 6, y: y - tick.text.size.height / 2))
        }

        var occupied = -CGFloat.infinity
        for (index, text) in dayLabels(geometry) {
            let x = min(
                max(0, geometry.midX(index) - text.size.width / 2),
                max(0, bounds.width - text.size.width)
            )
            guard x >= occupied + 4 else { continue }
            occupied = x + text.size.width
            if mode == .wallBarsAndGrossLine {
                context.strokeLineSegments(between: [
                    CGPoint(x: geometry.midX(index), y: geometry.area.minY),
                    CGPoint(x: geometry.midX(index), y: geometry.area.maxY),
                ])
            }
            text.string.draw(at: CGPoint(x: x, y: bounds.height - geometry.labelHeight))
        }
    }

    private func dayLabels(_ geometry: Geometry) -> [(Int, ChartText)] {
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        func text(_ string: String) -> ChartText {
            ChartText(string, font: font, color: .secondaryLabel)
        }
        guard mode != .wallBarsAndGrossLine else {
            let policy = DailyTimeSeriesChartLayoutPolicy(availableWidth: bounds.width)
            return DailyTimeSeriesXAxisPolicy.labelIndices(
                pointCount: points.count,
                maximumLabelCount: policy.maximumLabelCount
            ).map { ($0, text(points[$0].label)) }
        }
        let names = points.map { text($0.date.formatted(.dateTime.weekday(.abbreviated))) }
        let fits = names.allSatisfy { $0.size.width + 4 <= geometry.dayWidth }
        return Array((fits ? names : points.map { text($0.date.formatted(.dateTime.weekday(.narrow))) }).enumerated())
    }

    // MARK: - Accessibility

    private func updateAccessibilityElements(_ geometry: Geometry) {
        accessibilityElements = points.enumerated().map { index, point in
            let gross = "\(AppStrings.grossTime), \(DurationFormatter.spoken(point.grossSeconds))"
            let wall = "\(AppStrings.wallTime), \(DurationFormatter.spoken(point.wallSeconds))"
            let value = switch mode {
            case .grossBars: gross
            case .grossAndWallBars: "\(gross), \(wall)"
            case .wallBarsAndGrossLine: "\(wall), \(gross)"
            }
            return chartElement(
                label: point.date.formatted(.dateTime.weekday(.wide).month(.wide).day()),
                value: value,
                frame: CGRect(
                    x: geometry.area.minX + CGFloat(index) * geometry.dayWidth, y: geometry.area.minY,
                    width: geometry.dayWidth, height: geometry.area.height
                )
            )
        }
    }
}
