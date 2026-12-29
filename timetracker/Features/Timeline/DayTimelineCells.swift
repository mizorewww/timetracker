import UIKit

struct TimelinePlanBlockItem: Equatable {
    let taskID: UUID?
    let presentation: TimelineLinePresentation
    let timeRangeText: String
    let startTimeText: String
    let durationText: String
    let isRunning: Bool
    let placement: DayTimelineGeometry.PlanPlacement
    var lineID: UUID { placement.id }
}

struct TimelineActualSegmentItem: Equatable {
    let title: String
    let startedAt: Date
    let endedAt: Date?
    let visual: TaskVisualPresentation
    let placement: DayTimelineGeometry.ActualPlacement
    var segmentID: UUID { placement.id }
    var isRunning: Bool { endedAt == nil }
}

private func sizeTimePill(_ label: UILabel, text: String, font: UIFont, color: UIColor, maxWidth: CGFloat) -> CGSize {
    label.font = font
    label.backgroundColor = color
    label.text = text
    let sz = label.sizeThatFits(CGSize(width: max(0, maxWidth), height: .greatestFiniteMagnitude))
    return CGSize(width: min(max(0, maxWidth), ceil(sz.width) + 8), height: ceil(sz.height) + 4)
}

// MARK: - Plan Block Cell

final class TimelinePlanBlockCell: UICollectionViewCell {
    static let standardCapsuleX: CGFloat = 2
    static let standardCapsuleWidth: CGFloat = 40
    static let standardTrackCenterX: CGFloat = standardCapsuleX + standardCapsuleWidth / 2
    static let standardTextLeading: CGFloat = standardCapsuleX + standardCapsuleWidth + 10

    var onToggleComplete: (() -> Void)?

    private let trackLineView = UIView()
    private let capsuleView = UIView()
    private let iconView = UIImageView()
    private let metaLabel = UILabel()
    private let titleLabel = UILabel()
    private let checkboxButton = PressableButton()
    private var currentItem: TimelinePlanBlockItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemBackground
        trackLineView.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        capsuleView.layer.cornerCurve = .continuous
        iconView.contentMode = .scaleAspectFit
        titleLabel.numberOfLines = 2
        checkboxButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onToggleComplete?()
        }, for: .primaryActionTriggered)
        for v in [trackLineView, capsuleView, iconView, metaLabel, titleLabel] {
            v.isUserInteractionEnabled = false
            contentView.addSubview(v)
        }
        contentView.addSubview(checkboxButton)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            if cell.currentItem?.isRunning == true {
                cell.capsuleView.layer.borderColor = UIColor.systemRed.resolvedColor(with: cell.traitCollection).cgColor
            }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(item: TimelinePlanBlockItem) {
        currentItem = item
        let p = item.presentation
        capsuleView.backgroundColor = p.isCompleted ? p.accentColor.withAlphaComponent(0.42) : p.accentColor
        capsuleView.layer.borderWidth = item.isRunning ? 2 : 0
        capsuleView.layer.borderColor = item.isRunning ? UIColor.systemRed.resolvedColor(with: traitCollection).cgColor : nil

        var check = UIButton.Configuration.bare
        check.image = UIImage(systemName: p.isCompleted ? "checkmark.circle.fill" : "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
        check.baseForegroundColor = p.isCompleted ? p.accentColor.withAlphaComponent(0.75) : p.accentColor
        checkboxButton.configuration = check
        checkboxButton.accessibilityLabel = p.title
        checkboxButton.accessibilityValue = AppStrings.localized(p.isCompleted ? "editor.checklist.state.completed" : "editor.checklist.state.incomplete")
        checkboxButton.accessibilityHint = AppStrings.localized(p.isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete")
        checkboxButton.accessibilityIdentifier = "timeline.plan.check.\(item.lineID.uuidString)"

        accessibilityIdentifier = "timeline.plan.block.\(item.lineID.uuidString)"
        isAccessibilityElement = false
        contentView.isAccessibilityElement = true
        contentView.accessibilityTraits = .button
        contentView.accessibilityHint = AppStrings.localized("timeline.block.accessibilityHint")
        contentView.accessibilityLabel = [
            p.title, "\(item.timeRangeText) · \(item.durationText)", p.stepText,
            item.placement.isConflicting ? AppStrings.localized("timeline.conflict") : nil,
            item.isRunning ? AppStrings.running : nil,
            p.isCompleted ? AppStrings.localized("editor.checklist.state.completed") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        accessibilityElements = [contentView, checkboxButton]
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        guard b.width > 0, let item = currentItem else { return }

        let p = item.presentation
        let narrow = item.placement.isNarrowConflict
        let veryNarrow = narrow && (b.width < 95 || item.placement.laneCount >= 3)
        let capW: CGFloat = veryNarrow ? 6 : (narrow ? 8 : Self.standardCapsuleWidth)
        let capH = min(max(DayTimelineGeometry.minimumCapsuleHeight, item.placement.capsuleHeight), max(DayTimelineGeometry.minimumCapsuleHeight, b.height - 4))
        capsuleView.frame = CGRect(x: Self.standardCapsuleX, y: 2, width: capW, height: capH)
        capsuleView.layer.cornerRadius = min(capW, capH) / 2

        let trackY = capsuleView.frame.maxY + 1
        trackLineView.isHidden = !(item.placement.connectsToNext && b.height - trackY > 1)
        if !trackLineView.isHidden { trackLineView.frame = CGRect(x: capsuleView.frame.midX - 0.75, y: trackY, width: 1.5, height: b.height - trackY) }

        let check = Theme.minimumTarget
        let leading = narrow ? (capsuleView.frame.maxX + 4) : Self.standardTextLeading
        checkboxButton.frame = narrow
            ? CGRect(x: max(0, leading - 10), y: b.height - check, width: check, height: check)
            : CGRect(x: b.width - check, y: max(0, min((b.height - check) / 2, 4)), width: check, height: check)
        let trailing = narrow ? (b.width - 2) : (checkboxButton.frame.minX - 2)
        let textW = max(0, trailing - leading)

        // The circle is smaller than its button, so the line of the time may reach into it.
        let metaW = textW + (narrow ? 0 : 10)
        metaLabel.attributedText = buildMeta(item: item, style: veryNarrow ? .caption2 : .caption1, width: metaW)
        metaLabel.frame = CGRect(x: leading, y: 2, width: metaW, height: ceil(metaLabel.sizeThatFits(CGSize(width: metaW, height: .greatestFiniteMagnitude)).height))

        let titleFont = Theme.font(veryNarrow ? .caption1 : (narrow ? .footnote : .subheadline), weight: .semibold, compatibleWith: traitCollection)
        var attrs: [NSAttributedString.Key: Any] = [.font: titleFont, .foregroundColor: p.isCompleted ? UIColor.secondaryLabel : .label]
        if p.isCompleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedText = NSAttributedString(string: p.title, attributes: attrs)

        let titleTop = metaLabel.frame.maxY + 1
        let availH = max(0, (narrow ? checkboxButton.frame.minY : b.height) - 2 - titleTop)
        var titleX = leading
        iconView.isHidden = narrow
        if !narrow {
            let inCap = capH >= DayTimelineGeometry.capsuleIconThresholdHeight
            let captionFont = Theme.font(.caption1, weight: .medium, compatibleWith: traitCollection)
            let side = inCap ? min(capW - 8, capH - 6) : ceil(captionFont.pointSize * 1.25)
            iconView.tintColor = inCap ? .onTaskColor : (p.isCompleted ? p.accentColor.withAlphaComponent(0.55) : p.accentColor)
            let symbolConfig = inCap ? UIImage.SymbolConfiguration(pointSize: capH >= 34 ? 18 : 13, weight: .semibold) : UIImage.SymbolConfiguration(font: captionFont)
            iconView.image = UIImage(systemName: p.visual.symbolName, withConfiguration: symbolConfig)
            iconView.frame = inCap
                ? CGRect(x: capsuleView.frame.midX - side / 2, y: capsuleView.frame.midY - side / 2, width: side, height: side)
                : CGRect(x: titleX, y: titleTop + max(0, (min(availH, titleFont.lineHeight) - side) / 2), width: side, height: side)
            if !inCap { titleX += side + 4 }
        }
        titleLabel.frame = CGRect(x: titleX, y: titleTop, width: max(0, trailing - titleX), height: min(ceil(titleLabel.sizeThatFits(CGSize(width: max(0, trailing - titleX), height: availH)).height), availH))
    }

    private func buildMeta(item: TimelinePlanBlockItem, style: UIFont.TextStyle, width: CGFloat) -> NSAttributedString {
        let conflict = item.placement.isConflicting
        let timeFont = Theme.font(style, weight: conflict ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection)
        let muted: UIColor = item.presentation.isCompleted ? .tertiaryLabel : .secondaryLabel
        let base: [NSAttributedString.Key: Any] = [.font: Theme.font(style, monospacedDigits: true, compatibleWith: traitCollection), .foregroundColor: muted]
        let timeAttrs: [NSAttributedString.Key: Any] = [.font: timeFont, .foregroundColor: conflict ? UIColor.systemOrange : muted]
        func text(_ s: String, _ a: [NSAttributedString.Key: Any]) -> NSAttributedString { NSAttributedString(string: s, attributes: a) }

        let result = NSMutableAttributedString()
        if conflict, let img = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(font: timeFont))?.withTintColor(.systemOrange, renderingMode: .alwaysOriginal) {
            result.append(NSAttributedString(attachment: NSTextAttachment(image: img)))
            result.append(text(" ", timeAttrs))
        }
        if item.isRunning, !item.placement.isNarrowConflict {
            result.append(text(AppStrings.running, [.font: Theme.font(style, weight: .semibold, compatibleWith: traitCollection), .foregroundColor: UIColor.systemRed]))
            result.append(text(" · ", base))
        }
        let range = text(item.timeRangeText, timeAttrs)
        result.append(result.size().width + range.size().width <= width ? range : text(item.startTimeText, timeAttrs))
        let dur = text(" · \(item.durationText)", base)
        if let step = item.presentation.stepText {
            let stepStr = text(" · \(step)", base)
            if result.size().width + dur.size().width + 28 <= width {
                result.append(dur)
                result.append(stepStr)
            } else if result.size().width + 28 <= width {
                result.append(stepStr)
            }
        } else if result.size().width + dur.size().width <= width {
            result.append(dur)
        }
        return result
    }
}

// MARK: - Unified Gap Cell

final class TimelineGapCell: UICollectionViewCell {
    private let dashedLayer = CAShapeLayer()
    private let label = UILabel()
    private var isPlanGap = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashedLayer.fillColor = nil
        dashedLayer.lineWidth = 1.5
        dashedLayer.lineDashPattern = [3, 4]
        dashedLayer.lineCap = .round
        contentView.layer.addSublayer(dashedLayer)
        label.backgroundColor = .systemBackground
        label.layer.cornerRadius = 4
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        contentView.addSubview(label)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in cell.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(gap: DayTimelineGeometry.GapPlacement, isPlanGap: Bool) {
        self.isPlanGap = isPlanGap
        isUserInteractionEnabled = isPlanGap
        isAccessibilityElement = isPlanGap && gap.showsLabel
        label.font = Theme.font(isPlanGap ? .caption1 : .caption2, compatibleWith: traitCollection)
        label.numberOfLines = isPlanGap ? 1 : 2
        label.text = gap.showsLabel ? String(format: AppStrings.localized(isPlanGap ? "timeline.gap.freeFormat" : "timeline.actual.untrackedFormat"), DurationFormatter.compact(gap.interval.wholeSeconds)) : nil
        accessibilityLabel = label.text
        accessibilityTraits = isPlanGap ? .button : .staticText
        accessibilityHint = isPlanGap ? AppStrings.localized("timeline.gap.accessibilityHint") : nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        dashedLayer.strokeColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.75).cgColor
        let path = isPlanGap && bounds.height > 6 ? UIBezierPath() : nil
        path?.move(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: 2))
        path?.addLine(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: bounds.height - 2))
        dashedLayer.path = path?.cgPath

        let textX: CGFloat = isPlanGap ? (TimelinePlanBlockCell.standardTextLeading - 4) : 2
        let maxW = max(0, bounds.width - textX - 4)
        let size = label.sizeThatFits(CGSize(width: max(0, maxW - 8), height: .greatestFiniteMagnitude))
        let pillH = ceil(size.height) + 4
        label.isHidden = !(label.text != nil && bounds.height >= pillH + 4 && maxW >= 36)
        if !label.isHidden {
            label.frame = CGRect(x: textX, y: min((bounds.height - pillH) / 2, 12), width: min(maxW, ceil(size.width) + 8), height: pillH)
        }
    }
}

// MARK: - Actual Segment Cell

final class TimelineActualSegmentCell: UICollectionViewCell {
    private let solidBar = UIView()
    private let titleLabel = UILabel()
    private let runningDot = UIView()
    private let elapsedLabel = ElapsedTimeLabel()
    private var laneCount = 1
    private var isRunning = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        clipsToBounds = true
        solidBar.layer.cornerCurve = .continuous
        titleLabel.textColor = .label
        runningDot.backgroundColor = .systemRed
        runningDot.layer.cornerRadius = 3
        for v in [solidBar, titleLabel, runningDot, elapsedLabel] { contentView.addSubview(v) }
        isAccessibilityElement = true
        accessibilityHint = AppStrings.localized("timeline.editSegment")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        elapsedLabel.stop()
    }

    func configure(item: TimelineActualSegmentItem) {
        laneCount = item.placement.laneCount
        isRunning = item.isRunning
        titleLabel.font = Theme.font(.caption1, weight: .medium, compatibleWith: traitCollection)
        titleLabel.text = item.title
        let accent = UIColor.task(hex: item.visual.colorHex) ?? .systemBlue
        solidBar.backgroundColor = accent
        contentView.backgroundColor = UIColor { accent.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.22 : 0.12) }
        elapsedLabel.font = Theme.font(.caption2, weight: isRunning ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection)
        elapsedLabel.textColor = isRunning ? .systemRed : .secondaryLabel
        elapsedLabel.configure(startedAt: item.startedAt, endedAt: item.endedAt)
        let start = TimeDisplayFormatter.hourMinute(item.placement.interval.start)
        let end = TimeDisplayFormatter.hourMinute(item.placement.interval.end)
        accessibilityTraits = isRunning ? [.button, .updatesFrequently] : .button
        accessibilityLabel = item.title
        accessibilityValue = isRunning ? "\(start)–\(AppStrings.running)" : "\(start)–\(end), \(DurationFormatter.compact(item.placement.interval.wholeSeconds))"
        accessibilityIdentifier = "timeline.actual.\(item.segmentID.uuidString)"
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        guard b.width > 0 else { return }
        let barW: CGFloat = laneCount > 1 ? 4 : 5
        solidBar.frame = CGRect(x: 0, y: 0, width: barW, height: b.height)
        solidBar.layer.cornerRadius = barW / 2
        let isNarrow = b.width < 56
        let x = barW + (isNarrow ? 3 : 5)
        let w = max(0, b.width - x - (isNarrow ? 1 : 4))
        let (lineH, durH) = (ceil(titleLabel.font.lineHeight), ceil(elapsedLabel.font.lineHeight))
        // A narrow lane gives its height to the title, which wraps.
        elapsedLabel.isHidden = isNarrow || b.height < lineH + durH + 6
        runningDot.isHidden = elapsedLabel.isHidden || !isRunning
        titleLabel.numberOfLines = isNarrow ? 0 : 1
        let titleH = isNarrow ? titleLabel.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height : lineH
        titleLabel.frame = CGRect(x: x, y: 3, width: w, height: min(titleH, max(0, b.height - 6)))
        if !elapsedLabel.isHidden {
            let durY = titleLabel.frame.maxY + 1
            let durX = isRunning ? (x + 10) : x
            runningDot.frame = CGRect(x: x, y: durY + (durH - 6) / 2, width: 6, height: 6)
            elapsedLabel.frame = CGRect(x: durX, y: durY, width: max(0, b.width - durX - 4), height: durH)
        }
    }
}

// MARK: - Unified Axis Line

final class TimelineAxisLineView: UICollectionReusableView {
    private let label = UILabel()
    private let dotView = UIView()
    private let lineView = UIView()
    private var gutterWidth: CGFloat = 52
    private var isNow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.clipsToBounds = true
        label.layer.cornerCurve = .continuous
        dotView.backgroundColor = .systemRed
        dotView.layer.cornerRadius = 3
        for v in [label, dotView, lineView] { addSubview(v) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ axisLine: DayTimelineGeometry.AxisLine, gutterWidth: CGFloat) {
        self.gutterWidth = gutterWidth
        isNow = axisLine.isNow
        label.font = Theme.font(isNow ? .caption2 : .caption1, weight: isNow ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection)
        label.text = TimeDisplayFormatter.hourMinute(axisLine.date)
        label.isHidden = axisLine.hidesLabel
        label.textColor = isNow ? .white : .secondaryLabel
        label.textAlignment = isNow ? .center : .right
        label.backgroundColor = isNow ? .systemRed : .clear
        dotView.isHidden = !isNow
        lineView.backgroundColor = isNow ? .systemRed : UIColor.separator.withAlphaComponent(0.32)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        if isNow {
            dotView.frame = CGRect(x: gutterWidth - 7, y: bounds.midY - 3, width: 6, height: 6)
            lineView.frame = CGRect(x: dotView.frame.maxX, y: bounds.midY - 0.75, width: max(0, bounds.width - dotView.frame.maxX - 8), height: 1.5)
            let sz = sizeTimePill(label, text: label.text ?? "", font: label.font, color: .systemRed, maxWidth: dotView.frame.minX - 4)
            let h = min(bounds.height - 2, sz.height)
            label.frame = CGRect(x: dotView.frame.minX - sz.width - 2, y: bounds.midY - h / 2, width: sz.width, height: h)
            label.layer.cornerRadius = h / 2
        } else {
            lineView.frame = CGRect(x: gutterWidth, y: bounds.midY, width: max(0, bounds.width - gutterWidth - 8), height: 0.5)
            label.layer.cornerRadius = 0
            label.frame = CGRect(x: 4, y: 0, width: max(0, gutterWidth - 12), height: bounds.height)
        }
    }
}

// MARK: - Shared Placeholder & Resize Overlay

final class TimelineDropPlaceholderView: UIView {
    private let blockView = UIView()
    private let borderLayer = CAShapeLayer()
    private let tags = [UILabel(), UILabel()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.zPosition = 70
        blockView.layer.cornerRadius = 10
        blockView.layer.cornerCurve = .continuous
        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1.5
        borderLayer.lineDashPattern = [5, 4]
        blockView.layer.addSublayer(borderLayer)
        addSubview(blockView)
        for tag in tags {
            tag.textColor = .white
            tag.textAlignment = .center
            tag.clipsToBounds = true
            tag.layer.cornerCurve = .continuous
            addSubview(tag)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(interval: DateInterval, geometry: DayTimelineGeometry, layout: DayTimelineCollectionViewLayout, contentSize: CGSize, isConflicting: Bool) {
        guard contentSize.width > 0, let plan = layout.columnMetrics.plan else {
            isHidden = true
            return
        }
        frame = CGRect(origin: .zero, size: contentSize)
        let color = (isConflicting ? UIColor.systemOrange : .tintColor).resolvedColor(with: traitCollection)
        let (s, e) = (max(interval.start, geometry.dayInterval.start), min(max(interval.start, interval.end), geometry.dayInterval.end))
        let (startY, endY) = (layout.collectionY(fromAxisY: geometry.axis.position(of: s)), layout.collectionY(fromAxisY: geometry.axis.position(of: e)))
        let font = Theme.font(.caption2, weight: .semibold, monospacedDigits: true, compatibleWith: traitCollection)
        let gutterW = layout.columnMetrics.gutterWidth

        blockView.frame = CGRect(x: plan.x, y: startY, width: plan.width, height: max(DayTimelineGeometry.minimumCapsuleHeight, endY - startY))
        blockView.backgroundColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.14)
        borderLayer.strokeColor = color.cgColor
        borderLayer.path = UIBezierPath(roundedRect: blockView.bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10).cgPath

        let sizes = zip(tags, [interval.start, interval.end]).map { sizeTimePill($0, text: TimeDisplayFormatter.hourMinute($1), font: font, color: color, maxWidth: gutterW - 6) }
        let pillH = max(sizes[0].height, sizes[1].height)
        let midY = (startY + endY) / 2
        let ys = (endY - startY < pillH + 3) ? [midY - pillH / 2 - 1.5, midY + pillH / 2 + 1.5] : [startY, endY]
        for (i, tag) in tags.enumerated() {
            tag.frame = CGRect(x: gutterW - sizes[i].width - 4, y: ys[i] - sizes[i].height / 2, width: sizes[i].width, height: sizes[i].height)
            tag.layer.cornerRadius = sizes[i].height / 2
        }
        isHidden = false
    }
}

final class TimelineResizeOverlayView: UIView, UIGestureRecognizerDelegate {
    enum Edge { case top, bottom }

    /// With the way of the finger since it came down.
    var onResize: ((Edge, UIGestureRecognizer.State, CGFloat) -> Void)?
    weak var blockedScrollPan: UIGestureRecognizer?
    private let handles = [UIView(), UIView()]
    private var touchDownY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        isHidden = true
        layer.zPosition = 60
        layer.borderWidth = 2
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        for (handle, dotY) in zip(handles, [CGFloat(34), 10]) {
            let dot = CALayer()
            dot.borderWidth = 2.5
            dot.cornerRadius = 6
            dot.frame = CGRect(x: Theme.minimumTarget / 2 - 6, y: dotY - 6, width: 12, height: 12)
            handle.layer.addSublayer(dot)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
            press.minimumPressDuration = 0
            press.delegate = self
            handle.addGestureRecognizer(press)
            addSubview(handle)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(blockFrame: CGRect, accentColor: UIColor, showsTop: Bool, showsBottom: Bool) {
        let color = accentColor.resolvedColor(with: traitCollection).cgColor
        let bg = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        let size = Theme.minimumTarget
        frame = blockFrame
        layer.borderColor = color
        handles[0].isHidden = !showsTop
        handles[0].frame = CGRect(x: bounds.width - size, y: -34, width: size, height: size)
        handles[1].isHidden = !showsBottom
        handles[1].frame = CGRect(x: 0, y: bounds.height - 10, width: size, height: size)
        for dot in handles.compactMap({ $0.layer.sublayers?.first }) {
            dot.backgroundColor = bg
            dot.borderColor = color
        }
        isHidden = false
    }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool { !isHidden && handles.contains { !$0.isHidden && $0.frame.contains(point) } }
    func hitsHandle(atSuperviewPoint pt: CGPoint) -> Bool { !isHidden && point(inside: convert(pt, from: superview), with: nil) }
    func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other === blockedScrollPan }
    /// A recognizer begins a little after the touch, and a quick finger is on its way by then.
    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchDownY = touch.location(in: superview).y
        return true
    }

    @objc private func handleDrag(_ press: UILongPressGestureRecognizer) { onResize?(press.view === handles[0] ? .top : .bottom, press.state, press.location(in: superview).y - touchDownY) }
}
