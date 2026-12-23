import UIKit

/// Lets a page's chart grow from its baseline once, not again when scrolling
/// or navigation recreates the view.
final class ChartReveal {
    fileprivate var isPending = true
}

/// Gross and wall time per day, with a legend when both are shown.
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
        accessibilitySummary: String? = nil,
        reveal: ChartReveal? = nil
    ) {
        plotHeight.constant = height
        accessibilityLabel = accessibilityTitle
        accessibilityValue = accessibilitySummary
        plot.configure(points: points, mode: mode, reveal: reveal)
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

/// Draws the axes; the marks are views above them so they can move.
private final class DailyTimeSeriesPlotView: UIView {
    private struct MarkKey: Hashable {
        enum Series {
            case gross
            case wall
        }

        let series: Series
        let index: Int
    }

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
    private var reveal: ChartReveal?
    private let axis = ChartAxisView()
    private let marksView = UIView()
    private let line = ChartStrokeView()
    private var linePointCount = 0
    private lazy var marks = ChartMarks<MarkKey, UIView>(in: marksView)

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceLeftToRight
        axis.drawing = { [weak self] in self?.drawAxis(in: $0) }
        addSubview(axis)
        addSubview(marksView)
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(points: [DailyAnalyticsPoint], mode: DailyTimeSeriesChartMode, reveal: ChartReveal?) {
        self.reveal = reveal
        guard points != self.points || mode != self.mode else { return }
        Motion.animate(self) {
            self.points = points
            self.mode = mode
            self.setNeedsLayout()
        }
        axis.redraw()
    }

    private func geometry() -> Geometry {
        let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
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
        axis.frame = bounds
        let geometry = geometry()
        guard points.isEmpty == false, geometry.area.width > 0 else { return }
        updateAccessibilityElements(geometry)
        guard let reveal, reveal.isPending else { return place(geometry) }
        guard window != nil else { return }
        guard UIView.areAnimationsEnabled else {
            // Lists size and insert cells with animations off.
            Task { [weak self] in self?.setNeedsLayout() }
            return
        }
        reveal.isPending = false
        Motion.animate(marksView) { self.place(geometry) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    private func place(_ geometry: Geometry) {
        marksView.frame = bounds
        let wide = min(geometry.dayWidth * 0.62, 48)
        let narrow = min(geometry.dayWidth * 0.38, 30)
        let dot = min(8, geometry.dayWidth * 0.6)
        let indices = Array(points.indices)
        let keys = switch mode {
        case .grossBars: indices.map { MarkKey(series: .gross, index: $0) }
        case .grossAndWallBars, .wallBarsAndGrossLine:
            indices.map { MarkKey(series: .wall, index: $0) } + indices.map { MarkKey(series: .gross, index: $0) }
        }
        marks.update(keys) { key, mark in
            let midX = geometry.midX(key.index)
            let isGross = key.series == .gross
            let seconds = isGross ? points[key.index].grossSeconds : points[key.index].wallSeconds
            mark.backgroundColor = isGross ? Theme.grossTime : Theme.wallTime
            if isGross, mode == .wallBarsAndGrossLine {
                mark.frame = CGRect(x: midX - dot / 2, y: geometry.y(seconds) - dot / 2, width: dot, height: dot)
                mark.layer.cornerRadius = dot / 2
                mark.layer.maskedCorners = [
                    .layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner,
                ]
                return
            }
            let width = mode == .grossAndWallBars ? narrow : wide
            let x = mode != .grossAndWallBars ? midX - width / 2 : (isGross ? midX - width : midX)
            let height = seconds > 0 ? max(1, geometry.area.maxY - geometry.y(seconds)) : 0
            mark.frame = CGRect(x: x, y: geometry.area.maxY - height, width: width, height: height)
            mark.layer.cornerRadius = min(3, width / 2, height)
            mark.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        } collapse: { mark in
            mark.frame = CGRect(x: mark.frame.minX, y: geometry.area.maxY, width: mark.frame.width, height: 0)
        }
        placeLine(geometry)
    }

    private func placeLine(_ geometry: Geometry) {
        let positions = mode == .wallBarsAndGrossLine ? points.indices.map { index in
            CGPoint(x: geometry.midX(index), y: geometry.y(points[index].grossSeconds))
        } : []
        func path(_ positions: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: positions)
            return path
        }
        line.frame = bounds
        line.color = Theme.grossTime
        if positions.count != linePointCount {
            // Only paths of the same points can morph; a new one rises.
            linePointCount = positions.count
            UIView.performWithoutAnimation {
                line.stroke(path(positions.map { CGPoint(x: $0.x, y: geometry.area.maxY) }), width: 2)
            }
        }
        line.stroke(path(positions), width: 2)
    }

    // MARK: - Axes

    private func drawAxis(in context: CGContext) {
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
        let font = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traitCollection)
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
