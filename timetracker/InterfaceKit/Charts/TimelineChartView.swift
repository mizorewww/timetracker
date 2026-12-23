import UIKit

/// Ledger time on one axis: overlap lanes, compressed idle gaps, one
/// accessibility element per bar. Time runs down a narrow chart and across a
/// roomy one; a narrow chart with many lanes scrolls sideways.
final class TimelineChartView: WidthSizedView {
    private static let horizontalMinimumWidth: CGFloat = 520

    private let scrollView = UIScrollView()
    private let canvas = TimelineCanvasView()
    private var content = Content(.empty)
    private var verticalHeight: CGFloat = 360
    /// Projecting hundreds of entries is costly, and self-sizing asks for the
    /// same width several times.
    private var cached: (width: CGFloat, geometry: TimelineChartGeometry)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Time always runs left to right.
        semanticContentAttribute = .forceLeftToRight
        scrollView.semanticContentAttribute = .forceLeftToRight
        scrollView.showsVerticalScrollIndicator = false
        scrollView.addSubview(canvas)
        addSubview(scrollView)
    }

    /// `verticalHeight` is the least height of the narrow form.
    func configure(_ timeline: AnalyticsTimelineSnapshot, verticalHeight: CGFloat = 360) {
        guard timeline != content.timeline || verticalHeight != self.verticalHeight else { return }
        content = Content(timeline)
        self.verticalHeight = verticalHeight
        sizeDidChange()
    }

    override func sizeDidChange() {
        cached = nil
        super.sizeDidChange()
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        geometry(width: width).size.height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let geometry = geometry(width: bounds.width)
        scrollView.frame = bounds
        scrollView.contentSize = geometry.size
        canvas.frame = CGRect(origin: .zero, size: geometry.size)
        canvas.geometry = geometry
    }

    private func geometry(width: CGFloat) -> TimelineChartGeometry {
        if let cached, cached.width == width { return cached.geometry }
        let geometry = width >= Self.horizontalMinimumWidth
            ? TimelineChartGeometry.horizontal(content, width: width)
            : TimelineChartGeometry.vertical(content, width: width, minimumHeight: verticalHeight)
        cached = (width, geometry)
        return geometry
    }

    /// What a snapshot draws, independent of size.
    struct Content {
        let timeline: AnalyticsTimelineSnapshot
        let entries: [AnalyticsTimelineEntry]
        let displayInterval: DateInterval
        let compression: TimelineAxisCompression

        init(_ timeline: AnalyticsTimelineSnapshot) {
            self.timeline = timeline
            var seen = Set<TimelineEntryID>()
            entries = timeline.entries.filter { seen.insert($0.id).inserted }
            displayInterval = timeline.displayInterval ?? DateInterval(start: .distantPast, duration: 1)
            compression = timeline.axisCompression
                ?? TimelineAxisCompression(displayInterval: displayInterval, busyIntervals: [])
        }
    }
}

/// Every mark of the chart in canvas coordinates.
private struct TimelineChartGeometry {
    struct Bar {
        let entry: AnalyticsTimelineEntry
        let frame: CGRect
        let iconFrame: CGRect
    }

    struct GapLabel {
        let id: String
        let text: ChartText
        let frame: CGRect
        /// Joins a gutter label to its gap in the plot.
        var connector: (CGPoint, CGPoint)?
    }

    struct TickLabel {
        let text: ChartText
        let origin: CGPoint
    }

    var size: CGSize
    var bars: [Bar] = []
    var gridLines: [(CGPoint, CGPoint)] = []
    var gapLines: [(CGPoint, CGPoint)] = []
    var gapLabels: [GapLabel] = []
    var tickLabels: [TickLabel] = []

    private static let gapLabelPadding = CGSize(width: 6, height: 3)

    static func horizontal(_ content: TimelineChartView.Content, width: CGFloat) -> Self {
        let layout = TimelineChartLayout.self
        let bars = layout.bars(entries: content.entries, compression: content.compression, totalExtent: width)
        let gapTexts = gapTexts(content)
        let gapLayout = layout.horizontalGapLabels(
            gaps: content.compression.omittedGaps,
            compression: content.compression,
            axisLength: bars.axisLength,
            labelWidths: gapTexts.mapValues { $0.size.width + 2 * gapLabelPadding.width }
        )
        let gapLabelHeight = (gapTexts.values.map(\.size.height).max() ?? 0) + 2 * gapLabelPadding.height
        let plotHeight = layout.horizontalPlotHeight(laneCount: bars.laneCount)
        let axisTop = plotHeight + layout.horizontalGapAnnotationHeight(
            rowCount: gapLayout.rowCount, labelHeight: gapLabelHeight
        )
        let sample = tickText(content.displayInterval.start, isBoundary: true).size
        let ticks = layout.axisTicks(
            displayInterval: content.displayInterval,
            compression: content.compression,
            axisLength: bars.axisLength,
            minimumSpacing: max(84, sample.width * 1.4)
        )

        var geometry = Self(size: CGSize(
            width: width,
            height: axisTop + max(layout.horizontalAxisLabelHeight, sample.height + 4)
        ))
        let lanes = layout.lanes(axis: .horizontal, crossExtent: plotHeight, laneCount: bars.laneCount)
        geometry.bars = content.entries.compactMap { entry in
            guard let bar = bars.placementByID[entry.id] else { return nil }
            let frame = CGRect(
                x: bar.axisOrigin, y: lanes.offset(for: bar.lane),
                width: bar.axisExtent, height: lanes.laneExtent
            )
            return Bar(entry: entry, frame: frame, iconFrame: icon(centeredAt: CGPoint(x: frame.midX, y: frame.midY)))
        }
        for tick in ticks {
            let position = bars.axisLength * content.compression.ratio(for: tick.date)
            let text = tickText(tick.date, isBoundary: tick.role.isBoundary)
            geometry.gridLines.append((CGPoint(x: position, y: 0), CGPoint(x: position, y: plotHeight)))
            geometry.tickLabels.append(TickLabel(text: text, origin: CGPoint(
                x: layout.axisLabelOrigin(
                    position: position, axisLength: bars.axisLength, labelExtent: text.size.width, role: tick.role
                ),
                y: axisTop + 4
            )))
        }
        for gap in content.compression.omittedGaps {
            let position = gapPosition(gap, content, axisLength: bars.axisLength)
            geometry.gapLines.append((CGPoint(x: position, y: 0), CGPoint(x: position, y: plotHeight)))
        }
        geometry.gapLabels = gapLayout.placements.compactMap { placement in
            guard let text = gapTexts[placement.id] else { return nil }
            return GapLabel(id: placement.id, text: text, frame: CGRect(
                x: placement.axisOrigin,
                y: plotHeight + layout.horizontalAnnotationSpacing
                    + CGFloat(placement.row) * (gapLabelHeight + layout.horizontalGapLabelRowSpacing),
                width: placement.axisExtent,
                height: gapLabelHeight
            ))
        }
        return geometry
    }

    static func vertical(_ content: TimelineChartView.Content, width: CGFloat, minimumHeight: CGFloat) -> Self {
        let layout = TimelineChartLayout.self
        let gaps = content.compression.omittedGaps
        let height = layout.verticalTimelineHeight(minimumHeight: minimumHeight, gapLabelCount: gaps.count)
        let bars = layout.bars(entries: content.entries, compression: content.compression, totalExtent: height)
        let gapTexts = gapTexts(content)
        let gapLabelHeight = max(
            layout.verticalGapLabelHeight,
            (gapTexts.values.map(\.size.height).max() ?? 0) + 2 * gapLabelPadding.height
        )
        let sample = tickText(content.displayInterval.start, isBoundary: true).size
        let gutter = max(
            sample.width + 8,
            layout.verticalAxisLabelWidth(for: gapTexts.values.map { $0.size.width + 2 * gapLabelPadding.width })
        )
        let ticks = layout.verticalAxisTicks(
            displayInterval: content.displayInterval,
            compression: content.compression,
            axisLength: bars.axisLength,
            minimumSpacing: max(28, sample.height + 8),
            tickLabelHeight: sample.height,
            axisLabelWidth: gutter,
            gapLabelHeight: gapLabelHeight
        )

        var geometry = Self(size: CGSize(
            width: max(width, layout.verticalMinimumContentWidth(laneCount: bars.laneCount, axisLabelWidth: gutter)),
            height: height
        ))
        let plotWidth = geometry.size.width - gutter
        let lanes = layout.lanes(axis: .vertical, crossExtent: plotWidth, laneCount: bars.laneCount)
        geometry.bars = content.entries.compactMap { entry in
            guard let bar = bars.placementByID[entry.id] else { return nil }
            let frame = CGRect(
                x: gutter + lanes.offset(for: bar.lane), y: bar.axisOrigin,
                width: lanes.laneExtent, height: bar.axisExtent
            )
            return Bar(entry: entry, frame: frame, iconFrame: icon(centeredAt: CGPoint(
                x: frame.midX, y: frame.minY + layout.minimumBarFootprint / 2
            )))
        }
        for tick in ticks {
            let position = bars.axisLength * content.compression.ratio(for: tick.date)
            let text = tickText(tick.date, isBoundary: tick.role.isBoundary)
            geometry.gridLines.append((
                CGPoint(x: gutter, y: position), CGPoint(x: geometry.size.width, y: position)
            ))
            geometry.tickLabels.append(TickLabel(text: text, origin: CGPoint(x: 0, y: layout.axisLabelOrigin(
                position: position, axisLength: bars.axisLength, labelExtent: text.size.height, role: tick.role
            ))))
        }
        for gap in gaps {
            let position = gapPosition(gap, content, axisLength: bars.axisLength)
            geometry.gapLines.append((
                CGPoint(x: gutter, y: position), CGPoint(x: geometry.size.width, y: position)
            ))
        }
        geometry.gapLabels = layout.verticalGapLabels(
            gaps: gaps,
            compression: content.compression,
            axisLength: bars.axisLength,
            labelHeight: gapLabelHeight
        ).compactMap { placement in
            guard let text = gapTexts[placement.id] else { return nil }
            let size = CGSize(
                width: text.size.width + 2 * gapLabelPadding.width,
                height: text.size.height + 2 * gapLabelPadding.height
            )
            let midY = placement.axisOrigin + placement.axisExtent / 2
            let frame = CGRect(
                x: (gutter - size.width) / 2, y: midY - size.height / 2,
                width: size.width, height: size.height
            )
            return GapLabel(id: placement.id, text: text, frame: frame, connector: (
                CGPoint(x: frame.maxX, y: midY), CGPoint(x: gutter, y: placement.anchorPosition)
            ))
        }
        return geometry
    }

    private static func gapPosition(
        _ gap: TimelineOmittedGap,
        _ content: TimelineChartView.Content,
        axisLength: CGFloat
    ) -> CGFloat {
        axisLength * content.compression.ratio(forCompressedOffset: gap.compressedMidpointOffset)
    }

    private static func icon(centeredAt center: CGPoint) -> CGRect {
        let extent = TimelineChartLayout.barIconExtent
        return CGRect(x: center.x - extent / 2, y: center.y - extent / 2, width: extent, height: extent)
    }

    private static func gapTexts(_ content: TimelineChartView.Content) -> [String: ChartText] {
        let font = Theme.font(.caption2, weight: .medium)
        let format = AppStrings.localized("analytics.timeline.gap.omitted")
        return Dictionary(uniqueKeysWithValues: content.compression.omittedGaps.map { gap in
            let text = String(format: format, DurationFormatter.compact(Int(gap.duration)))
            return (gap.id, ChartText(text, font: font, color: .secondaryLabel))
        })
    }

    private static func tickText(_ date: Date, isBoundary: Bool) -> ChartText {
        ChartText(
            TimeDisplayFormatter.hourMinute(date),
            font: Theme.font(.footnote, weight: isBoundary ? .semibold : .regular, monospacedDigits: true),
            color: isBoundary ? .label : .secondaryLabel
        )
    }
}

private final class TimelineCanvasView: UIView, UIToolTipInteractionDelegate {
    var geometry: TimelineChartGeometry? {
        didSet {
            elements = nil
            setNeedsDisplay()
        }
    }

    private var elements: [Any]?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        let toolTip = UIToolTipInteraction()
        toolTip.delegate = self
        addInteraction(toolTip)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_: CGRect) {
        guard let geometry, let context = UIGraphicsGetCurrentContext() else { return }
        context.setLineWidth(1)
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.16).cgColor)
        geometry.gridLines.forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.32).cgColor)
        geometry.gapLabels.compactMap(\.connector).forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.42).cgColor)
        context.setLineDash(phase: 0, lengths: [4, 4])
        geometry.gapLines.forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }

        for bar in geometry.bars {
            context.fillRounded(bar.frame, radius: 6, color: UIColor(hex: bar.entry.colorHex) ?? .systemBlue)
            drawIcon(bar)
        }
        for label in geometry.gapLabels {
            context.fillRounded(label.frame, radius: label.frame.height / 2, color: .tertiarySystemFill)
            label.text.draw(centeredIn: label.frame)
        }
        for label in geometry.tickLabels { label.text.string.draw(at: label.origin) }
    }

    private func drawIcon(_ bar: TimelineChartGeometry.Bar) {
        let configuration = UIImage.SymbolConfiguration(pointSize: TimelineChartLayout.barIconExtent)
        guard let image = UIImage(systemName: bar.entry.iconName, withConfiguration: configuration)?
            .withTintColor(.contrasting(withHex: bar.entry.colorHex), renderingMode: .alwaysOriginal)
        else { return }
        let scale = min(bar.iconFrame.width / image.size.width, bar.iconFrame.height / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: CGRect(
            x: bar.iconFrame.midX - size.width / 2, y: bar.iconFrame.midY - size.height / 2,
            width: size.width, height: size.height
        ))
    }

    override var accessibilityElements: [Any]? {
        get {
            if let elements { return elements }
            guard let geometry else { return nil }
            let bars = geometry.bars.map { bar in
                chartElement(
                    label: bar.entry.title,
                    value: Self.range(bar.entry),
                    frame: bar.frame,
                    identifier: "timeline.bar.\(bar.entry.id.stableSortKey)"
                )
            }
            let gaps = geometry.gapLabels.map { gap in
                chartElement(
                    label: gap.text.string.string, value: "", frame: gap.frame, identifier: "timeline.gap.\(gap.id)"
                )
            }
            elements = bars + gaps
            return elements
        }
        set { elements = newValue }
    }

    func toolTipInteraction(
        _: UIToolTipInteraction,
        configurationAt point: CGPoint
    ) -> UIToolTipConfiguration? {
        guard let bar = geometry?.bars.first(where: { $0.frame.contains(point) }) else { return nil }
        return UIToolTipConfiguration(toolTip: "\(bar.entry.title) \(Self.range(bar.entry))", in: bar.frame)
    }

    private static func range(_ entry: AnalyticsTimelineEntry) -> String {
        "\(TimeDisplayFormatter.hourMinute(entry.startedAt))–\(TimeDisplayFormatter.hourMinute(entry.endedAt))"
    }
}
