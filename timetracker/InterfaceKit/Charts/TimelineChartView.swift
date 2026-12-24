import UIKit

/// A day as a calendar shows it: time runs down, records of the same time stand
/// side by side, and a long break is one line.
final class TimelineChartView: WidthSizedView {
    private static let laneSpacing: CGFloat = 6

    private let axis = ChartAxisView()
    private lazy var bars = ChartMarks<UUID, TimelineBarView>(in: self)
    private var entries: [AnalyticsTimelineEntry] = []
    private var onSelect: (UUID) -> Void = { _ in }
    private var timeline = TimelineLayout(entries: [], minimumBar: 0, breakExtent: 0)
    private var ticks: [(position: CGFloat, text: ChartText)] = []
    private var breakTexts: [ChartText] = []
    /// The width of the times beside the plot.
    private var gutter: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis.drawing = { [weak self] in self?.drawAxis(in: $0) }
        addSubview(axis)
    }

    /// `onSelect` gets the record whose bar was tapped.
    func configure(_ snapshot: AnalyticsTimelineSnapshot, onSelect: @escaping (UUID) -> Void) {
        self.onSelect = onSelect
        guard snapshot.entries != entries else { return }
        Motion.animate(self) {
            self.entries = snapshot.entries
            self.sizeDidChange()
        }
    }

    override func sizeDidChange() {
        let line = TimelineBarView.font.lineHeight.rounded(.up)
        let previousHeight = height(forWidth: 0)
        timeline = TimelineLayout(entries: entries, minimumBar: line + 10, breakExtent: line + 18)
        let hour = Theme.font(.footnote, monospacedDigits: true)
        let boundary = Theme.font(.footnote, weight: .semibold, monospacedDigits: true)
        let marks = timeline.ticks(spacing: hour.lineHeight * 2)
        ticks = marks.enumerated().map { index, tick in
            let isBoundary = index == 0 || index == marks.count - 1
            return (tick.position, ChartText(
                TimeDisplayFormatter.hourMinute(tick.date),
                font: isBoundary ? boundary : hour,
                color: isBoundary ? .label : .secondaryLabel
            ))
        }
        gutter = (ticks.map(\.text.size.width).max() ?? 0) + 12
        breakTexts = timeline.breaks.map { pause in
            ChartText(
                String(
                    format: AppStrings.localized("analytics.timeline.gap.omitted"),
                    DurationFormatter.compact(Int(pause.interval.duration))
                ),
                font: TimelineBarView.font,
                color: .secondaryLabel
            )
        }
        super.sizeDidChange()
        // Another size redraws anyway.
        if height(forWidth: 0) == previousHeight { axis.redraw() }
    }

    /// The last time stands on the line where the last record ends, not beside
    /// the record as if it began then.
    override func height(forWidth _: CGFloat) -> CGFloat {
        (timeline.length + (ticks.last?.text.size.height ?? 0) / 2).rounded(.up)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        axis.frame = bounds
        let places = Dictionary(uniqueKeysWithValues: timeline.bars.map { ($0.entry.id, $0) })
        bars.update(timeline.bars.map(\.entry.id)) { [weak self] id, view in
            guard let self, let bar = places[id] else { return }
            let laneWidth = (bounds.width - gutter + Self.laneSpacing) / CGFloat(bar.laneCount)
            view.onTap = { [weak self] in self?.onSelect(id) }
            view.show(bar.entry, frame: CGRect(
                x: gutter + CGFloat(bar.lane) * laneWidth, y: bar.span.lowerBound + 1,
                width: laneWidth - Self.laneSpacing, height: bar.span.upperBound - bar.span.lowerBound - 2
            ))
            view.alpha = 1
        } collapse: { view in
            view.alpha = 0
        }
        accessibilityElements = timeline.bars.compactMap { bars[$0.entry.id] }
            + zip(timeline.breaks, breakTexts).map { pause, text in
                chartElement(label: text.string.string, value: "", frame: breakRow(pause))
            }
    }

    private func drawAxis(in context: CGContext) {
        context.setLineWidth(1)
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.16).cgColor)
        for tick in ticks {
            context.strokeLineSegments(between: [
                CGPoint(x: gutter, y: tick.position), CGPoint(x: bounds.width, y: tick.position),
            ])
        }
        context.setStrokeColor(UIColor.secondaryLabel.withAlphaComponent(0.42).cgColor)
        context.setLineDash(phase: 0, lengths: [4, 4])
        let rows = timeline.breaks.map(breakRow)
        for (row, text) in zip(rows, breakTexts) {
            let side = max(0, (row.width - text.size.width) / 2 - 8)
            context.strokeLineSegments(between: [
                CGPoint(x: row.minX, y: row.midY), CGPoint(x: row.minX + side, y: row.midY),
                CGPoint(x: row.maxX - side, y: row.midY), CGPoint(x: row.maxX, y: row.midY),
            ])
        }
        // Last, because text changes the color lines are drawn in.
        for (row, text) in zip(rows, breakTexts) { text.draw(centeredIn: row) }
        for (position, text) in ticks {
            text.string.draw(at: CGPoint(x: 0, y: max(0, position - text.size.height / 2)))
        }
    }

    private func breakRow(_ pause: TimelineLayout.Break) -> CGRect {
        CGRect(
            x: gutter, y: pause.span.lowerBound,
            width: bounds.width - gutter, height: pause.span.upperBound - pause.span.lowerBound
        )
    }
}

/// Icon and title at the top of the bar, or only the icon where the title has
/// no room.
private final class TimelineBarView: UIView {
    static var font: UIFont {
        Theme.font(.caption2, weight: .medium)
    }

    private static let iconExtent: CGFloat = 12

    private let icon = UIImageView()
    private let title = UILabel()
    private let toolTip = UIToolTipInteraction()
    private var entry: AnalyticsTimelineEntry?
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: Self.iconExtent)
        icon.tintColor = .onTaskColor
        title.font = Self.font
        title.adjustsFontForContentSizeCategory = true
        title.textColor = .onTaskColor
        addSubview(icon)
        addSubview(title)
        addInteraction(toolTip)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = AppStrings.localized("timeline.editSegment")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func tap() {
        onTap?()
    }

    override func accessibilityActivate() -> Bool {
        tap()
        return true
    }

    func show(_ entry: AnalyticsTimelineEntry, frame: CGRect) {
        self.frame = frame
        let extent = Self.iconExtent
        let titleHeight = title.font.lineHeight
        let titleWidth = frame.width - extent - 20
        let hasTitle = titleWidth >= 40
        let midY = min(titleHeight / 2 + 6, frame.height / 2)
        icon.frame = CGRect(
            x: hasTitle ? 8 : (frame.width - extent) / 2, y: midY - extent / 2, width: extent, height: extent
        )
        title.isHidden = hasTitle == false
        title.frame = CGRect(x: icon.frame.maxX + 5, y: midY - titleHeight / 2, width: titleWidth, height: titleHeight)
        guard entry != self.entry else { return }
        self.entry = entry
        backgroundColor = UIColor.task(hex: entry.visual.colorHex) ?? .systemBlue
        icon.image = UIImage(systemName: entry.visual.symbolName)
        title.text = entry.title
        accessibilityLabel = entry.title
        let start = TimeDisplayFormatter.hourMinute(entry.startedAt)
        let end = TimeDisplayFormatter.hourMinute(entry.endedAt)
        accessibilityValue = "\(start)–\(end)"
        accessibilityIdentifier = "timeline.bar.\(entry.id.uuidString)"
        toolTip.defaultToolTip = "\(entry.title) \(start)–\(end)"
    }
}
