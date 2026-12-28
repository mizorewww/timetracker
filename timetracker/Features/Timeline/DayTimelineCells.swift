import SnapKit
import UIKit

/// Visual model for one scheduled plan block on the timeline.
struct TimelinePlanBlockItem: Equatable {
    let lineID: UUID
    let taskID: UUID?
    let presentation: TimelineLinePresentation
    let timeRangeText: String
    let durationText: String
    let isRunning: Bool
    let placement: DayTimelineGeometry.PlanPlacement
    let hasFollowingTrack: Bool
}

/// Visual model for one actual `TimeSegment` bar on the timeline.
struct TimelineActualSegmentItem: Equatable {
    let segmentID: UUID
    let title: String
    let startedAt: Date
    let endedAt: Date?
    let visual: TaskVisualPresentation
    let placement: DayTimelineGeometry.ActualPlacement

    var isRunning: Bool { endedAt == nil }
}

// MARK: - Plan Block Cell (Structured-style 40 pt capsule + time + bold title + circle checkbox)

final class TimelinePlanBlockCell: UICollectionViewCell {
    static let standardCapsuleX: CGFloat = 2
    static let standardCapsuleWidth: CGFloat = 40
    static let standardTrackCenterX: CGFloat = standardCapsuleX + standardCapsuleWidth / 2
    static let standardTextLeading: CGFloat = standardCapsuleX + standardCapsuleWidth + 10

    var onToggleComplete: (() -> Void)?

    private let trackLineView = UIView()
    private let capsuleView = UIView()
    private let capsuleIconView = UIImageView()
    private let runningRingView = UIView()
    private let resizeHandleBar = UIView()
    private let metaLabel = UILabel()
    private let inlineIcon = IconView(.caption1)
    private let titleLabel = UILabel()
    private let titleRow = UIStackView()
    private let checkboxButton = PressableButton()

    private var currentItem: TimelinePlanBlockItem?
    private var liveTimeOverride: (range: String, duration: String)?
    private var liveCapsuleHeightOverride: CGFloat?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        trackLineView.backgroundColor = UIColor.separator.withAlphaComponent(0.55)
        runningRingView.layer.borderWidth = 2
        capsuleView.layer.cornerCurve = .continuous
        capsuleIconView.contentMode = .scaleAspectFit
        capsuleIconView.tintColor = .onTaskColor
        resizeHandleBar.layer.cornerCurve = .continuous
        for v in [trackLineView, runningRingView, capsuleView, capsuleIconView, resizeHandleBar, titleRow] {
            v.isUserInteractionEnabled = false
        }
        capsuleView.addSubview(capsuleIconView)

        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.adjustsFontSizeToFitWidth = true
        metaLabel.minimumScaleFactor = 0.78
        metaLabel.baselineAdjustment = .alignCenters

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleRow.alignment = .center
        titleRow.spacing = 4
        titleRow.addArrangedSubview(inlineIcon)
        titleRow.addArrangedSubview(titleLabel)

        checkboxButton.configuration = .bare
        checkboxButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onToggleComplete?()
        }, for: .primaryActionTriggered)

        for v in [trackLineView, runningRingView, capsuleView, resizeHandleBar, metaLabel, titleRow, checkboxButton] {
            contentView.addSubview(v)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (cell: Self, _) in
            if let item = cell.currentItem {
                cell.applyColors(for: item)
                cell.setNeedsLayout()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentItem = nil
        liveTimeOverride = nil
        liveCapsuleHeightOverride = nil
        onToggleComplete = nil
        accessibilityCustomActions = nil
    }

    func configure(
        item: TimelinePlanBlockItem,
        liveTime: (range: String, duration: String)? = nil,
        liveCapsuleHeight: CGFloat? = nil
    ) {
        currentItem = item
        liveTimeOverride = liveTime
        liveCapsuleHeightOverride = liveCapsuleHeight

        let pres = item.presentation
        inlineIcon.configure(symbol: pres.visual.symbolName, tint: pres.isCompleted ? pres.accentColor.withAlphaComponent(0.55) : pres.accentColor)

        var attrs: [NSAttributedString.Key: Any] = [
            .font: Theme.font(.subheadline, weight: .semibold),
            .foregroundColor: pres.isCompleted ? UIColor.secondaryLabel : .label,
        ]
        if pres.isCompleted { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        titleLabel.attributedText = NSAttributedString(string: pres.title, attributes: attrs)

        var checkConfig = UIButton.Configuration.bare
        checkConfig.image = UIImage(
            systemName: pres.isCompleted ? "checkmark.circle.fill" : "circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        )
        checkConfig.baseForegroundColor = pres.isCompleted ? pres.accentColor.withAlphaComponent(0.75) : pres.accentColor
        checkboxButton.configuration = checkConfig
        checkboxButton.accessibilityLabel = pres.title
        checkboxButton.accessibilityValue = AppStrings.localized(pres.isCompleted ? "editor.checklist.state.completed" : "editor.checklist.state.incomplete")
        checkboxButton.accessibilityHint = AppStrings.localized(pres.isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete")
        checkboxButton.accessibilityIdentifier = "timeline.plan.check.\(item.lineID.uuidString)"

        applyColors(for: item)
        accessibilityIdentifier = "timeline.plan.block.\(item.lineID.uuidString)"
        isAccessibilityElement = false
        contentView.isAccessibilityElement = true
        contentView.accessibilityTraits = .button
        let range = liveTime?.range ?? item.timeRangeText
        let duration = liveTime?.duration ?? item.durationText
        contentView.accessibilityLabel = [
            pres.title, "\(range) · \(duration)", pres.taskSubtitle,
            item.placement.isConflicting ? AppStrings.localized("timeline.conflict") : nil,
            item.isRunning ? AppStrings.running : nil,
            pres.isCompleted ? AppStrings.localized("editor.checklist.state.completed") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        contentView.accessibilityHint = AppStrings.localized("timeline.block.accessibilityHint")
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item = currentItem else { return }

        let bounds = contentView.bounds
        let pres = item.presentation
        // Normal blocks use bold 40 pt capsules; only narrow side-by-side conflicting lanes slim down.
        let isNarrowLane = item.placement.laneCount > 1 && bounds.width < 156
        let capsuleW: CGFloat = isNarrowLane ? 10 : Self.standardCapsuleWidth
        let maxCapsuleH = max(DayTimelineGeometry.minimumCapsuleHeight, bounds.height - 4)
        let capsuleH = min(max(DayTimelineGeometry.minimumCapsuleHeight, liveCapsuleHeightOverride ?? item.placement.capsuleHeight), maxCapsuleH)

        capsuleView.frame = CGRect(x: Self.standardCapsuleX, y: 2, width: capsuleW, height: capsuleH)
        capsuleView.layer.cornerRadius = min(capsuleW, capsuleH) / 2

        let showsIconInCapsule = isNarrowLane == false && capsuleH >= DayTimelineGeometry.capsuleIconThresholdHeight
        capsuleIconView.isHidden = showsIconInCapsule == false
        inlineIcon.isHidden = showsIconInCapsule
        if showsIconInCapsule {
            let iconPointSize: CGFloat = capsuleH >= 34 ? 18 : 13
            capsuleIconView.image = UIImage(
                systemName: pres.visual.symbolName,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: iconPointSize, weight: .semibold)
            )
            let side = min(capsuleW - 8, capsuleH - 6)
            capsuleIconView.frame = CGRect(x: (capsuleW - side) / 2, y: (capsuleH - side) / 2, width: side, height: side)
        }

        runningRingView.isHidden = item.isRunning == false
        if item.isRunning {
            runningRingView.frame = capsuleView.frame.insetBy(dx: -2.5, dy: -2.5)
            runningRingView.layer.cornerRadius = min(runningRingView.bounds.width, runningRingView.bounds.height) / 2
        }

        let handleW: CGFloat = isNarrowLane ? 8 : 16
        let handleInside = capsuleH >= 36 && isNarrowLane == false
        let handleY = handleInside ? (capsuleView.frame.maxY - 6) : min(bounds.height - 4, capsuleView.frame.maxY + 3)
        resizeHandleBar.frame = CGRect(x: capsuleView.frame.midX - handleW / 2, y: handleY, width: handleW, height: 3)
        resizeHandleBar.layer.cornerRadius = 1.5
        resizeHandleBar.backgroundColor = handleInside ? UIColor.onTaskColor.withAlphaComponent(0.68) : pres.accentColor.withAlphaComponent(0.55)

        let trackStartY = handleInside ? (capsuleView.frame.maxY + 1) : (resizeHandleBar.frame.maxY + 2)
        trackLineView.isHidden = (item.hasFollowingTrack && bounds.height - trackStartY > 3) == false
        if trackLineView.isHidden == false {
            trackLineView.frame = CGRect(x: capsuleView.frame.midX - 0.75, y: trackStartY, width: 1.5, height: bounds.height - trackStartY)
        }

        let checkSize = Theme.minimumTarget
        let textLeading = isNarrowLane ? (capsuleView.frame.maxX + 5) : Self.standardTextLeading
        let stackCheckBelow = isNarrowLane && bounds.height >= 84
        let showCheck = isNarrowLane == false || stackCheckBelow || bounds.width >= textLeading + checkSize + 76
        checkboxButton.isHidden = showCheck == false
        let textTrailing: CGFloat
        if showCheck == false {
            textTrailing = bounds.width - 2
        } else if stackCheckBelow {
            checkboxButton.frame = CGRect(x: bounds.width - checkSize, y: bounds.height - checkSize, width: checkSize, height: checkSize)
            textTrailing = bounds.width - 2
        } else {
            checkboxButton.frame = CGRect(x: bounds.width - checkSize, y: max(0, min((bounds.height - checkSize) / 2, 4)), width: checkSize, height: checkSize)
            textTrailing = checkboxButton.frame.minX - 2
        }

        let textW = max(20, textTrailing - textLeading)
        metaLabel.attributedText = buildFittingMetadata(item: item, availableWidth: textW)
        let metaH = ceil(metaLabel.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude)).height)
        metaLabel.frame = CGRect(x: textLeading, y: 2, width: textW, height: metaH)

        let titleTop = metaLabel.frame.maxY + 1
        let maxBottom = stackCheckBelow ? (checkboxButton.frame.minY - 2) : (bounds.height - 2)
        let availTitleH = max(0, maxBottom - titleTop)
        let iconW: CGFloat = inlineIcon.isHidden ? 0 : (inlineIcon.intrinsicContentSize.width + 4)
        let titleFit = titleLabel.sizeThatFits(CGSize(width: max(12, textW - iconW), height: availTitleH))
        let titleH = min(ceil(max(titleFit.height, inlineIcon.isHidden ? 0 : inlineIcon.intrinsicContentSize.height)), availTitleH)
        titleRow.frame = CGRect(x: textLeading, y: titleTop, width: textW, height: titleH)
        accessibilityElements = showCheck ? [contentView, checkboxButton] : [contentView]
    }

    /// 44 pt tall resize handle hit rect restricted strictly to the capsule column.
    func resizeHandleHitRect(in targetView: UIView) -> CGRect {
        let minY = max(-8, capsuleView.frame.maxY - Theme.minimumTarget / 2)
        let maxY = min(bounds.height + 12, minY + Theme.minimumTarget)
        let rectW = max(capsuleView.frame.width + 8, Theme.minimumTarget)
        let localRect = CGRect(x: max(-4, capsuleView.frame.midX - rectW / 2), y: minY, width: rectW, height: max(Theme.minimumTarget, maxY - minY))
        return convert(localRect, to: targetView)
    }

    private func applyColors(for item: TimelinePlanBlockItem) {
        let pres = item.presentation
        capsuleView.backgroundColor = pres.isCompleted ? pres.accentColor.withAlphaComponent(0.42) : pres.accentColor
        runningRingView.layer.borderColor = UIColor.systemRed.resolvedColor(with: traitCollection).cgColor
    }

    /// Priority-ordered metadata: "冲突" / "计时中" first, start–end always complete,
    /// duration and task subtitle appended only when they fit `availableWidth`.
    private func buildFittingMetadata(item: TimelinePlanBlockItem, availableWidth: CGFloat) -> NSAttributedString {
        let font = Theme.font(.caption1, monospacedDigits: true)
        let boldFont = Theme.font(.caption1, weight: .semibold)
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: item.presentation.isCompleted ? UIColor.tertiaryLabel : .secondaryLabel,
        ]
        let sep = NSAttributedString(string: " · ", attributes: baseAttrs)
        let result = NSMutableAttributedString()
        if item.placement.isConflicting {
            result.append(NSAttributedString(string: AppStrings.localized("timeline.conflict"), attributes: [.font: boldFont, .foregroundColor: UIColor.systemOrange]))
            result.append(sep)
        }
        if item.isRunning {
            result.append(NSAttributedString(string: AppStrings.running, attributes: [.font: boldFont, .foregroundColor: UIColor.systemRed]))
            result.append(sep)
        }
        result.append(NSAttributedString(string: liveTimeOverride?.range ?? item.timeRangeText, attributes: baseAttrs))

        for suffix in [liveTimeOverride?.duration ?? item.durationText, item.presentation.taskSubtitle].compactMap(\.self) where suffix.isEmpty == false {
            let chunk = NSAttributedString(string: " · \(suffix)", attributes: baseAttrs)
            if result.size().width + chunk.size().width <= availableWidth { result.append(chunk) }
        }
        return result
    }
}

// MARK: - Plan Gap Cell (Dashed vertical line aligned to 40 pt capsule centerline)

final class TimelinePlanGapCell: UICollectionViewCell {
    private let dashedLayer = CAShapeLayer()
    private let label = UILabel()
    private var showsLabel = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashedLayer.fillColor = nil
        dashedLayer.lineWidth = 1.5
        dashedLayer.lineDashPattern = [3, 4]
        dashedLayer.lineCap = .round
        contentView.layer.addSublayer(dashedLayer)

        label.font = Theme.font(.caption1)
        label.textColor = .tertiaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)

        accessibilityTraits = .button
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in cell.updateStroke() }
        updateStroke()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(gap: DayTimelineGeometry.GapPlacement) {
        showsLabel = gap.showsLabel
        isAccessibilityElement = gap.showsLabel
        if gap.showsLabel {
            let text = String(format: AppStrings.localized("timeline.gap.freeFormat"), DurationFormatter.compact(gap.interval.wholeSeconds))
            label.text = text
            accessibilityLabel = text
            accessibilityHint = AppStrings.localized("timeline.gap.accessibilityHint")
        } else {
            label.text = nil
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        if bounds.height > 6 {
            path.move(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: 2))
            path.addLine(to: CGPoint(x: TimelinePlanBlockCell.standardTrackCenterX, y: bounds.height - 2))
        }
        dashedLayer.path = path.cgPath

        let textX = TimelinePlanBlockCell.standardTextLeading
        let textW = max(0, bounds.width - textX - 4)
        let size = label.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude))
        label.isHidden = (showsLabel && bounds.height >= size.height + 6 && textW > 48) == false
        if label.isHidden == false {
            label.frame = CGRect(x: textX, y: (bounds.height - size.height) / 2, width: textW, height: ceil(size.height))
        }
    }

    private func updateStroke() {
        dashedLayer.strokeColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.75).cgColor
    }
}

// MARK: - Actual Segment Cell

final class TimelineActualSegmentCell: UICollectionViewCell {
    private let tintView = UIView()
    private let solidBar = UIView()
    private let titleLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private let runningDot = UIView()
    private let durationRow = UIStackView()
    private let textStack = UIStackView()
    private var currentItem: TimelineActualSegmentItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        tintView.layer.cornerRadius = 6
        tintView.layer.cornerCurve = .continuous
        solidBar.layer.cornerCurve = .continuous
        contentView.addSubview(tintView)
        contentView.addSubview(solidBar)

        titleLabel.font = Theme.font(.caption1, weight: .medium)
        titleLabel.textColor = .label
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.lineBreakMode = .byTruncatingTail

        runningDot.backgroundColor = .systemRed
        runningDot.layer.cornerRadius = 3
        runningDot.snp.makeConstraints { $0.size.equalTo(6) }

        durationRow.alignment = .center
        durationRow.spacing = 4
        durationRow.addArrangedSubview(runningDot)
        durationRow.addArrangedSubview(elapsedLabel)

        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(durationRow)
        contentView.addSubview(textStack)

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = AppStrings.localized("timeline.editSegment")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in
            if let item = cell.currentItem { cell.applyColors(for: item) }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        elapsedLabel.stop()
        currentItem = nil
    }

    func configure(item: TimelineActualSegmentItem) {
        currentItem = item
        titleLabel.text = item.title
        applyColors(for: item)

        elapsedLabel.font = Theme.font(.caption2, weight: item.isRunning ? .semibold : .regular, monospacedDigits: true)
        elapsedLabel.textColor = item.isRunning ? .systemRed : .secondaryLabel
        elapsedLabel.configure(startedAt: item.startedAt, endedAt: item.endedAt)
        runningDot.hide(when: item.isRunning == false)

        let start = TimeDisplayFormatter.hourMinute(item.placement.interval.start)
        let end = TimeDisplayFormatter.hourMinute(item.placement.interval.end)
        accessibilityTraits = item.isRunning ? [.button, .updatesFrequently] : .button
        accessibilityLabel = item.title
        accessibilityValue = item.isRunning
            ? "\(start)–\(AppStrings.running)"
            : "\(start)–\(end), \(DurationFormatter.compact(item.placement.interval.wholeSeconds))"
        accessibilityIdentifier = "timeline.actual.\(item.segmentID.uuidString)"
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let item = currentItem else { return }
        tintView.frame = contentView.bounds
        let barW: CGFloat = item.placement.laneCount > 1 ? 4 : 5
        solidBar.frame = CGRect(x: 0, y: 0, width: barW, height: contentView.bounds.height)
        solidBar.layer.cornerRadius = barW / 2

        let textX = barW + 5
        let textW = max(0, contentView.bounds.width - textX - 4)
        textStack.isHidden = textW < 24
        guard textStack.isHidden == false else { return }

        let lineH = ceil(titleLabel.font.lineHeight)
        let durH = ceil(elapsedLabel.font.lineHeight)
        let twoLines = contentView.bounds.height >= lineH + durH + 6
        durationRow.hide(when: twoLines == false)
        textStack.frame = CGRect(x: textX, y: 3, width: textW, height: min(contentView.bounds.height - 6, lineH + (twoLines ? durH + 2 : 0)))
    }

    private func applyColors(for item: TimelineActualSegmentItem) {
        let accent = UIColor.task(hex: item.visual.colorHex) ?? .systemBlue
        solidBar.backgroundColor = accent
        tintView.backgroundColor = accent.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.12)
    }
}

// MARK: - Untracked Gap & Supplementaries

final class TimelineUntrackedGapCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.font = Theme.font(.caption2)
        label.textColor = .tertiaryLabel
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(gap: DayTimelineGeometry.GapPlacement) {
        label.text = String(format: AppStrings.localized("timeline.actual.untrackedFormat"), DurationFormatter.compact(gap.interval.wholeSeconds))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let availW = max(0, bounds.width - 8)
        let size = label.sizeThatFits(CGSize(width: availW, height: .greatestFiniteMagnitude))
        label.isHidden = (bounds.height >= size.height + 10 && availW >= 32) == false
        if label.isHidden == false {
            label.frame = CGRect(x: 4, y: (bounds.height - size.height) / 2, width: availW, height: ceil(size.height))
        }
    }
}

final class TimelineHourTickView: UICollectionReusableView {
    private let label = UILabel()
    private let hairline = UIView()
    private var gutterWidth: CGFloat = 52

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.font = Theme.font(.caption1, monospacedDigits: true)
        label.textColor = .secondaryLabel
        label.textAlignment = .right
        label.adjustsFontForContentSizeCategory = true
        hairline.backgroundColor = UIColor.separator.withAlphaComponent(0.32)
        addSubview(label)
        addSubview(hairline)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(tick: DayTimelineGeometry.HourTick, gutterWidth: CGFloat) {
        self.gutterWidth = gutterWidth
        label.text = TimeDisplayFormatter.hourMinute(tick.date)
        label.isHidden = tick.isHiddenByNowLine
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 4, y: 0, width: max(20, gutterWidth - 12), height: bounds.height)
        hairline.frame = CGRect(x: gutterWidth, y: bounds.midY, width: max(0, bounds.width - gutterWidth - 8), height: 0.5)
    }
}

final class TimelineNowLineView: UICollectionReusableView {
    private let pillView = UIView()
    private let timeLabel = UILabel()
    private let dotView = UIView()
    private let lineView = UIView()
    private var gutterWidth: CGFloat = 52

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for v in [pillView, dotView, lineView] { v.backgroundColor = .systemRed; addSubview(v) }
        pillView.layer.cornerCurve = .continuous
        dotView.layer.cornerRadius = 3.5
        timeLabel.font = Theme.font(.caption2, weight: .semibold, monospacedDigits: true)
        timeLabel.textColor = .white
        timeLabel.textAlignment = .center
        timeLabel.adjustsFontForContentSizeCategory = true
        pillView.addSubview(timeLabel)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(now: Date, gutterWidth: CGFloat) {
        self.gutterWidth = gutterWidth
        timeLabel.text = TimeDisplayFormatter.hourMinute(now)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let textSize = timeLabel.sizeThatFits(CGSize(width: max(24, gutterWidth - 10), height: bounds.height))
        let pillW = min(max(36, ceil(textSize.width) + 8), gutterWidth - 6)
        let pillH = min(bounds.height - 2, ceil(textSize.height) + 4)
        pillView.frame = CGRect(x: max(2, gutterWidth - pillW - 6), y: bounds.midY - pillH / 2, width: pillW, height: pillH)
        pillView.layer.cornerRadius = pillH / 2
        timeLabel.frame = pillView.bounds
        dotView.frame = CGRect(x: gutterWidth - 3.5, y: bounds.midY - 3.5, width: 7, height: 7)
        lineView.frame = CGRect(x: gutterWidth, y: bounds.midY - 0.75, width: max(0, bounds.width - gutterWidth - 8), height: 1.5)
    }
}

final class TimelineDropPreviewView: UIView {
    private let borderLayer = CAShapeLayer()
    private let label = UILabel()
    private var isConflicting = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1.5
        borderLayer.lineDashPattern = [5, 4]
        layer.addSublayer(borderLayer)
        label.font = Theme.font(.caption1, weight: .semibold, monospacedDigits: true)
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.applyColors() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(interval: DateInterval, isConflicting: Bool) {
        self.isConflicting = isConflicting
        let range = "\(TimeDisplayFormatter.hourMinute(interval.start))–\(TimeDisplayFormatter.hourMinute(interval.end))"
        label.text = isConflicting ? "\(AppStrings.localized("timeline.conflict")) · \(range)" : range
        applyColors()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10).cgPath
        label.frame = bounds.insetBy(dx: 10, dy: 4)
    }

    private func applyColors() {
        let color = (isConflicting ? UIColor.systemOrange : .tintColor).resolvedColor(with: traitCollection)
        borderLayer.strokeColor = color.cgColor
        backgroundColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.12)
        label.textColor = color
    }
}
