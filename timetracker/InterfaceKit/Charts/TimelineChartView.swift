import UIKit

/// Ledger time on one axis: overlap lanes, compressed idle gaps, one
/// accessibility element per bar. Time runs down a narrow chart and across a
/// roomy one; a narrow chart with many lanes scrolls sideways.
final class TimelineChartView: WidthSizedView {
    private static let horizontalMinimumWidth: CGFloat = 520

    private let scrollView = UIScrollView()
    private let canvas = TimelineCanvasView()
    private var content = AnalyticsTimelineSnapshot.empty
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

    /// `verticalHeight` is the least height of the narrow form. `onSelect` gets
    /// the record whose bar was tapped.
    func configure(
        _ timeline: AnalyticsTimelineSnapshot,
        verticalHeight: CGFloat,
        onSelect: @escaping (UUID) -> Void
    ) {
        canvas.onSelect = onSelect
        guard timeline != content || verticalHeight != self.verticalHeight else { return }
        Motion.animate(self) {
            self.content = timeline
            self.verticalHeight = verticalHeight
            self.sizeDidChange()
        }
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
}

/// Every mark of the chart in canvas coordinates.
private struct TimelineChartGeometry {
    struct Bar {
        let entry: AnalyticsTimelineEntry
        let frame: CGRect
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

    static func horizontal(_ content: AnalyticsTimelineSnapshot, width: CGFloat) -> Self {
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
            return Bar(entry: entry, frame: frame)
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

    static func vertical(_ content: AnalyticsTimelineSnapshot, width: CGFloat, minimumHeight: CGFloat) -> Self {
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
        let laneCounts = layout.sharedLaneCounts(bars.placementByID.values)
        geometry.bars = content.entries.compactMap { entry in
            guard let bar = bars.placementByID[entry.id], let laneCount = laneCounts[entry.id] else { return nil }
            let lanes = layout.lanes(axis: .vertical, crossExtent: plotWidth, laneCount: laneCount)
            let frame = CGRect(
                x: gutter + lanes.offset(for: bar.lane), y: bar.axisOrigin,
                width: lanes.laneExtent, height: bar.axisExtent
            )
            return Bar(entry: entry, frame: frame)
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
        _ content: AnalyticsTimelineSnapshot,
        axisLength: CGFloat
    ) -> CGFloat {
        axisLength * content.compression.ratio(forCompressedOffset: gap.compressedMidpointOffset)
    }

    private static func gapTexts(_ content: AnalyticsTimelineSnapshot) -> [String: ChartText] {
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

/// Draws the axis and labels; the bars are views above them so they can move.
private final class TimelineCanvasView: UIView {
    var onSelect: ((UUID) -> Void)?
    var geometry: TimelineChartGeometry? {
        didSet {
            setNeedsLayout()
            // Another size redraws anyway.
            if geometry?.size == oldValue?.size { axis.redraw() }
        }
    }

    private let axis = ChartAxisView()

    private lazy var bars = ChartMarks<UUID, TimelineBarView>(in: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis.drawing = { [weak self] in self?.drawAxis(in: $0) }
        addSubview(axis)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        axis.frame = bounds
        guard let geometry else { return }
        let places = Dictionary(uniqueKeysWithValues: geometry.bars.map { ($0.entry.id, $0) })
        bars.update(geometry.bars.map(\.entry.id)) { [weak self] id, view in
            guard let bar = places[id] else { return }
            view.onTap = { self?.onSelect?(id) }
            view.show(bar)
            view.alpha = 1
        } collapse: { view in
            view.alpha = 0
        }
        accessibilityElements = geometry.bars.compactMap { bars[$0.entry.id] } + geometry.gapLabels.map { gap in
            chartElement(
                label: gap.text.string.string, value: "", frame: gap.frame, identifier: "timeline.gap.\(gap.id)"
            )
        }
    }

    private func drawAxis(in context: CGContext) {
        guard let geometry else { return }
        context.setLineWidth(1)
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.16).cgColor)
        geometry.gridLines.forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.32).cgColor)
        geometry.gapLabels.compactMap(\.connector).forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.42).cgColor)
        context.setLineDash(phase: 0, lengths: [4, 4])
        geometry.gapLines.forEach { context.strokeLineSegments(between: [$0.0, $0.1]) }
        for label in geometry.gapLabels {
            context.fillRounded(label.frame, radius: label.frame.height / 2, color: .tertiarySystemFill)
            label.text.draw(centeredIn: label.frame)
        }
        for label in geometry.tickLabels { label.text.string.draw(at: label.origin) }
    }
}

/// Icon and title at the start of the bar, or only the icon where the title
/// has no room.
private final class TimelineBarView: UIView {
    private let icon = UIImageView()
    private let title = UILabel()
    private let toolTip = UIToolTipInteraction()
    private var entry: AnalyticsTimelineEntry?
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 6
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: TimelineChartLayout.barIconExtent)
        title.font = Theme.font(.caption2, weight: .medium)
        title.adjustsFontForContentSizeCategory = true
        addSubview(icon)
        addSubview(title)
        addInteraction(toolTip)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = AppStrings.localized("timeline.editSegment")
    }

    @objc private func tap() {
        onTap?()
    }

    override func accessibilityActivate() -> Bool {
        tap()
        return true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ bar: TimelineChartGeometry.Bar) {
        frame = bar.frame
        layer.cornerRadius = min(6, bar.frame.width / 2, bar.frame.height / 2)
        let extent = TimelineChartLayout.barIconExtent
        let padding = TimelineChartLayout.barIconPadding
        let titleWidth = bar.frame.width - extent - 4 * padding
        let hasTitle = titleWidth >= 40
        icon.frame = CGRect(
            x: hasTitle ? 2 * padding : (bar.frame.width - extent) / 2,
            y: min(padding + 2, (bar.frame.height - extent) / 2), width: extent, height: extent
        )
        let titleHeight = title.font.lineHeight
        title.isHidden = hasTitle == false
        title.frame = CGRect(
            x: icon.frame.maxX + padding, y: icon.frame.midY - titleHeight / 2, width: titleWidth, height: titleHeight
        )
        let entry = bar.entry
        guard entry != self.entry else { return }
        self.entry = entry
        backgroundColor = UIColor(hex: entry.visual.colorHex) ?? .systemBlue
        icon.image = UIImage(systemName: entry.visual.symbolName)
        icon.tintColor = .contrasting(withHex: entry.visual.colorHex)
        title.text = entry.title
        title.textColor = icon.tintColor
        accessibilityLabel = entry.title
        let start = TimeDisplayFormatter.hourMinute(entry.startedAt)
        let end = TimeDisplayFormatter.hourMinute(entry.endedAt)
        accessibilityValue = "\(start)–\(end)"
        accessibilityIdentifier = "timeline.bar.\(entry.id.uuidString)"
        toolTip.defaultToolTip = "\(entry.title) \(start)–\(end)"
    }
}
