import UIKit

struct TimelinePlanBlockItem: Equatable {
    let taskID: UUID?
    let presentation: TimelineLinePresentation
    let timeRangeText: String
    let durationText: String
    let isRunning: Bool
    let placement: DayTimelineGeometry.PlanPlacement
    let hasFollowingTrack: Bool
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
    private let resizeHandleBar = UIView()
    private let metaLabel = UILabel()
    private let titleLabel = UILabel()
    private let checkboxButton = PressableButton()

    private var currentItem: TimelinePlanBlockItem?
    private var liveResize: (range: String, duration: String, capsuleHeight: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        trackLineView.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        capsuleView.layer.cornerCurve = .continuous
        iconView.contentMode = .scaleAspectFit
        resizeHandleBar.layer.cornerCurve = .continuous
        resizeHandleBar.layer.cornerRadius = 1.5
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.adjustsFontSizeToFitWidth = true
        metaLabel.minimumScaleFactor = 0.78
        metaLabel.baselineAdjustment = .alignCenters
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        checkboxButton.configuration = .bare
        checkboxButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onToggleComplete?()
        }, for: .primaryActionTriggered)
        for v in [trackLineView, capsuleView, iconView, resizeHandleBar, metaLabel, titleLabel] {
            v.isUserInteractionEnabled = false
            contentView.addSubview(v)
        }
        contentView.addSubview(checkboxButton)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            if let item = cell.currentItem { cell.configure(item: item) }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(item: TimelinePlanBlockItem) {
        currentItem = item
        liveResize = nil
        let p = item.presentation
        capsuleView.backgroundColor = p.isCompleted ? p.accentColor.withAlphaComponent(0.42) : p.accentColor
        capsuleView.layer.borderWidth = item.isRunning ? 2 : 0
        capsuleView.layer.borderColor = item.isRunning ? UIColor.systemRed.resolvedColor(with: traitCollection).cgColor : nil

        var attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(.subheadline, weight: .semibold, compatibleWith: traitCollection),
            .foregroundColor: p.isCompleted ? UIColor.secondaryLabel : .label,
        ]
        if p.isCompleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedText = NSAttributedString(string: p.title, attributes: attrs)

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
            p.title, "\(item.timeRangeText) · \(item.durationText)", p.taskSubtitle,
            item.placement.isConflicting ? AppStrings.localized("timeline.conflict") : nil,
            item.isRunning ? AppStrings.running : nil,
            p.isCompleted ? AppStrings.localized("editor.checklist.state.completed") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        accessibilityElements = [contentView, checkboxButton]
        setNeedsLayout()
    }

    func showLiveResize(fullInterval: DateInterval, dayInterval: DateInterval) {
        let clipped = max(0, min(fullInterval.end, dayInterval.end).timeIntervalSince(max(fullInterval.start, dayInterval.start)))
        liveResize = (
            TimelinePlanActions.timeRangeText(fullInterval: fullInterval, dayInterval: dayInterval),
            DurationFormatter.compact(fullInterval.wholeSeconds),
            max(DayTimelineGeometry.minimumCapsuleHeight, CGFloat(clipped) * DayTimelineGeometry.pointsPerSecond)
        )
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item = currentItem else { return }

        let b = contentView.bounds
        let p = item.presentation
        let narrow = item.placement.isNarrowConflict
        let capW: CGFloat = narrow ? 10 : Self.standardCapsuleWidth
        let capH = min(max(DayTimelineGeometry.minimumCapsuleHeight, liveResize?.capsuleHeight ?? item.placement.capsuleHeight), max(DayTimelineGeometry.minimumCapsuleHeight, b.height - 4))
        capsuleView.frame = CGRect(x: Self.standardCapsuleX, y: 2, width: capW, height: capH)
        capsuleView.layer.cornerRadius = min(capW, capH) / 2

        let handleW: CGFloat = narrow ? 8 : 16
        let handleInside = capH >= 36 && !narrow
        let handleY = handleInside ? (capsuleView.frame.maxY - 6) : min(b.height - 4, capsuleView.frame.maxY + 3)
        resizeHandleBar.frame = CGRect(x: capsuleView.frame.midX - handleW / 2, y: handleY, width: handleW, height: 3)
        resizeHandleBar.backgroundColor = handleInside ? UIColor.onTaskColor.withAlphaComponent(0.68) : p.accentColor.withAlphaComponent(0.55)

        let trackY = handleInside ? (capsuleView.frame.maxY + 1) : (resizeHandleBar.frame.maxY + 2)
        trackLineView.isHidden = !(item.hasFollowingTrack && b.height - trackY > 3)
        if !trackLineView.isHidden { trackLineView.frame = CGRect(x: capsuleView.frame.midX - 0.75, y: trackY, width: 1.5, height: b.height - trackY) }

        let check = Theme.minimumTarget
        let leading = narrow ? (capsuleView.frame.maxX + 5) : Self.standardTextLeading
        checkboxButton.contentHorizontalAlignment = narrow ? .leading : .center
        checkboxButton.frame = narrow
            ? CGRect(x: leading, y: b.height - check, width: check, height: check)
            : CGRect(x: b.width - check, y: max(0, min((b.height - check) / 2, 4)), width: check, height: check)
        let trailing = narrow ? (b.width - 2) : (checkboxButton.frame.minX - 2)
        let textW = max(20, trailing - leading)
        metaLabel.attributedText = buildFittingMetadata(item: item, availableWidth: textW)
        metaLabel.frame = CGRect(x: leading, y: 2, width: textW, height: ceil(metaLabel.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude)).height))

        let titleTop = metaLabel.frame.maxY + 1
        let availH = max(0, (narrow ? checkboxButton.frame.minY : b.height) - 2 - titleTop)
        var titleX = leading
        iconView.isHidden = narrow
        if !narrow {
            let inCap = capH >= DayTimelineGeometry.capsuleIconThresholdHeight
            let captionFont = Theme.font(.caption1, weight: .medium, compatibleWith: traitCollection)
            let side = inCap ? min(capW - 8, capH - 6) : ceil(captionFont.pointSize * 1.25)
            let cfg: UIImage.SymbolConfiguration = inCap ? .init(pointSize: capH >= 34 ? 18 : 13, weight: .semibold) : .init(font: captionFont)
            iconView.tintColor = inCap ? .onTaskColor : (p.isCompleted ? p.accentColor.withAlphaComponent(0.55) : p.accentColor)
            iconView.image = UIImage(systemName: p.visual.symbolName, withConfiguration: cfg)
            iconView.frame = inCap
                ? CGRect(x: capsuleView.frame.midX - side / 2, y: capsuleView.frame.midY - side / 2, width: side, height: side)
                : CGRect(x: titleX, y: titleTop + max(0, (min(availH, Theme.font(.subheadline, weight: .semibold, compatibleWith: traitCollection).lineHeight) - side) / 2), width: side, height: side)
            if !inCap { titleX += side + 4 }
        }
        let titleW = max(12, trailing - titleX)
        titleLabel.frame = CGRect(x: titleX, y: titleTop, width: titleW, height: min(ceil(titleLabel.sizeThatFits(CGSize(width: titleW, height: availH)).height), availH))
    }

    func resizeHandleHitRect(in targetView: UIView) -> CGRect {
        let minY = max(-8, capsuleView.frame.maxY - Theme.minimumTarget / 2)
        let maxY = min(bounds.height + 12, minY + Theme.minimumTarget)
        let rectW = max(capsuleView.frame.width + 8, Theme.minimumTarget)
        return convert(CGRect(x: max(-4, capsuleView.frame.midX - rectW / 2), y: minY, width: rectW, height: max(Theme.minimumTarget, maxY - minY)), to: targetView)
    }

    private func buildFittingMetadata(item: TimelinePlanBlockItem, availableWidth: CGFloat) -> NSAttributedString {
        let base: [NSAttributedString.Key: Any] = [
            .font: Theme.font(.caption1, monospacedDigits: true, compatibleWith: traitCollection),
            .foregroundColor: item.presentation.isCompleted ? UIColor.tertiaryLabel : .secondaryLabel,
        ]
        let bold = Theme.font(.caption1, weight: .semibold, compatibleWith: traitCollection)
        let result = NSMutableAttributedString()
        for (flag, text, color) in [
            (item.placement.isConflicting, AppStrings.localized("timeline.conflict"), UIColor.systemOrange),
            (item.isRunning, AppStrings.running, UIColor.systemRed),
        ] where flag {
            result.append(NSAttributedString(string: text, attributes: [.font: bold, .foregroundColor: color]))
            result.append(NSAttributedString(string: " · ", attributes: base))
        }
        result.append(NSAttributedString(string: liveResize?.range ?? item.timeRangeText, attributes: base))
        for suffix in [liveResize?.duration ?? item.durationText, item.presentation.taskSubtitle].compactMap(\.self) where !suffix.isEmpty {
            let chunk = NSAttributedString(string: " · \(suffix)", attributes: base)
            if result.size().width + chunk.size().width <= availableWidth { result.append(chunk) }
        }
        return result
    }
}

// MARK: - Unified Gap Cell (Plan free gap + Actual untracked gap)

final class TimelineGapCell: UICollectionViewCell {
    private let dashedLayer = CAShapeLayer()
    private let backdropView = UIView()
    private let label = UILabel()
    private var isPlanGap = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        dashedLayer.fillColor = nil
        dashedLayer.lineWidth = 1.5
        dashedLayer.lineDashPattern = [3, 4]
        dashedLayer.lineCap = .round
        contentView.layer.addSublayer(dashedLayer)
        backdropView.backgroundColor = .systemBackground
        backdropView.layer.cornerRadius = 4
        backdropView.layer.cornerCurve = .continuous
        contentView.addSubview(backdropView)
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingTail
        backdropView.addSubview(label)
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
        label.text = gap.showsLabel
            ? String(format: AppStrings.localized(isPlanGap ? "timeline.gap.freeFormat" : "timeline.actual.untrackedFormat"), DurationFormatter.compact(gap.interval.wholeSeconds))
            : nil
        accessibilityLabel = label.text
        accessibilityTraits = isPlanGap ? .button : .staticText
        accessibilityHint = isPlanGap ? AppStrings.localized("timeline.gap.accessibilityHint") : nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dashedLayer.strokeColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.75).cgColor
        let path = isPlanGap && bounds.height > 6 ? UIBezierPath() : nil
        path?.move(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: 2))
        path?.addLine(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: bounds.height - 2))
        dashedLayer.path = path?.cgPath

        let textX: CGFloat = isPlanGap ? (TimelinePlanBlockCell.standardTextLeading - 4) : 2
        let maxW = max(0, bounds.width - textX - 4)
        let size = label.sizeThatFits(CGSize(width: max(0, maxW - 8), height: .greatestFiniteMagnitude))
        let pillW = min(maxW, ceil(size.width) + 8)
        let pillH = ceil(size.height) + 4
        backdropView.isHidden = !(label.text != nil && bounds.height >= pillH + 4 && maxW >= 36)
        if !backdropView.isHidden {
            backdropView.frame = CGRect(x: textX, y: min((bounds.height - pillH) / 2, 12), width: pillW, height: pillH)
            label.frame = CGRect(x: 4, y: 2, width: pillW - 8, height: ceil(size.height))
        }
    }
}

// MARK: - Actual Segment Cell

final class TimelineActualSegmentCell: UICollectionViewCell {
    private let solidBar = UIView()
    private let titleLabel = UILabel()
    private let runningDot = UIView()
    private let elapsedLabel = ElapsedTimeLabel()
    private var currentItem: TimelineActualSegmentItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        contentView.layer.cornerRadius = 6
        contentView.layer.cornerCurve = .continuous
        solidBar.layer.cornerCurve = .continuous
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingTail
        runningDot.backgroundColor = .systemRed
        runningDot.layer.cornerRadius = 3
        for v in [solidBar, titleLabel, runningDot, elapsedLabel] { contentView.addSubview(v) }
        isAccessibilityElement = true
        accessibilityHint = AppStrings.localized("timeline.editSegment")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            if let item = cell.currentItem { cell.configure(item: item) }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        elapsedLabel.stop()
    }

    func configure(item: TimelineActualSegmentItem) {
        currentItem = item
        titleLabel.font = Theme.font(.caption1, weight: .medium, compatibleWith: traitCollection)
        titleLabel.text = item.title
        let accent = UIColor.task(hex: item.visual.colorHex) ?? .systemBlue
        solidBar.backgroundColor = accent
        contentView.backgroundColor = accent.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.12)
        elapsedLabel.font = Theme.font(.caption2, weight: item.isRunning ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection)
        elapsedLabel.textColor = item.isRunning ? .systemRed : .secondaryLabel
        elapsedLabel.configure(startedAt: item.startedAt, endedAt: item.endedAt)
        let start = TimeDisplayFormatter.hourMinute(item.placement.interval.start)
        let end = TimeDisplayFormatter.hourMinute(item.placement.interval.end)
        accessibilityTraits = item.isRunning ? [.button, .updatesFrequently] : .button
        accessibilityLabel = item.title
        accessibilityValue = item.isRunning ? "\(start)–\(AppStrings.running)" : "\(start)–\(end), \(DurationFormatter.compact(item.placement.interval.wholeSeconds))"
        accessibilityIdentifier = "timeline.actual.\(item.segmentID.uuidString)"
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item = currentItem else { return }
        let barW: CGFloat = item.placement.laneCount > 1 ? 4 : 5
        solidBar.frame = CGRect(x: 0, y: 0, width: barW, height: contentView.bounds.height)
        solidBar.layer.cornerRadius = barW / 2
        let x = barW + 5
        let w = max(0, contentView.bounds.width - x - 4)
        let lineH = ceil(titleLabel.font.lineHeight)
        let durH = ceil(elapsedLabel.font.lineHeight)
        let showTitle = w >= 24
        let showDur = showTitle && contentView.bounds.height >= lineH + durH + 6
        titleLabel.isHidden = !showTitle
        elapsedLabel.isHidden = !showDur
        runningDot.isHidden = !(showDur && item.isRunning)
        if showTitle { titleLabel.frame = CGRect(x: x, y: 3, width: w, height: min(lineH, max(0, contentView.bounds.height - 6))) }
        if showDur {
            let durY = titleLabel.frame.maxY + 1
            let durX = item.isRunning ? (x + 10) : x
            runningDot.frame = CGRect(x: x, y: durY + (durH - 6) / 2, width: 6, height: 6)
            elapsedLabel.frame = CGRect(x: durX, y: durY, width: max(0, contentView.bounds.width - durX - 4), height: durH)
        }
    }
}

// MARK: - Unified Axis Line (Hour Ticks + Current-Time Line) & Drop Preview

final class TimelineAxisLineView: UICollectionReusableView {
    private let label = UILabel()
    private let dotView = UIView()
    private let lineView = UIView()
    private var gutterWidth: CGFloat = 52
    private var isNow = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        isUserInteractionEnabled = false
        label.clipsToBounds = true
        label.layer.cornerCurve = .continuous
        dotView.backgroundColor = .systemRed
        dotView.layer.cornerRadius = 3.5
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
        let lineW = max(0, bounds.width - gutterWidth - 8)
        lineView.frame = CGRect(x: gutterWidth, y: bounds.midY - (isNow ? 0.75 : 0), width: lineW, height: isNow ? 1.5 : 0.5)
        if isNow {
            let size = label.sizeThatFits(CGSize(width: max(24, gutterWidth - 8), height: bounds.height))
            let pillW = min(max(36, ceil(size.width) + 10), gutterWidth - 6)
            let pillH = min(bounds.height - 2, ceil(size.height) + 4)
            label.frame = CGRect(x: max(2, gutterWidth - pillW - 6), y: bounds.midY - pillH / 2, width: pillW, height: pillH)
            label.layer.cornerRadius = pillH / 2
            dotView.frame = CGRect(x: gutterWidth - 3.5, y: bounds.midY - 3.5, width: 7, height: 7)
        } else {
            label.layer.cornerRadius = 0
            label.frame = CGRect(x: 4, y: 0, width: max(20, gutterWidth - 12), height: bounds.height)
        }
    }
}

final class TimelineDropPreviewView: UILabel {
    private let borderLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        maximumContentSizeCategory = IconView.maximumContentSizeCategory
        isHidden = true
        lineBreakMode = .byTruncatingTail
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1.5
        borderLayer.lineDashPattern = [5, 4]
        layer.addSublayer(borderLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(interval: DateInterval, isConflicting: Bool) {
        let range = "\(TimeDisplayFormatter.hourMinute(interval.start))–\(TimeDisplayFormatter.hourMinute(interval.end))"
        let color = (isConflicting ? UIColor.systemOrange : .tintColor).resolvedColor(with: traitCollection)
        borderLayer.strokeColor = color.cgColor
        backgroundColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.12)
        font = Theme.font(.caption1, weight: .semibold, monospacedDigits: true, compatibleWith: traitCollection)
        textColor = color
        text = isConflicting ? "\(AppStrings.localized("timeline.conflict")) · \(range)" : range
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 10, dy: 4))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10).cgPath
    }
}
