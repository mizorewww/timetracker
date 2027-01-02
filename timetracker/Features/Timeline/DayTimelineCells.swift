import SnapKit
import UIKit

struct TimelinePlanBlockItem: Equatable {
    let taskID: UUID?
    let presentation: TimelineLinePresentation
    let timeRangeText: String
    /// How much of the plan is recorded, while its timer runs.
    let progress: CGFloat?
    /// Runs into another one, while both are still to be done.
    let isConflicting: Bool
    /// Side by side with others, its circle is below the text.
    let isStacked: Bool
    let placement: DayTimelineGeometry.PlanPlacement
    var isRunning: Bool { progress != nil }
    var lineID: UUID { placement.id }
    var durationText: String { DurationFormatter.compact(placement.fullInterval.wholeSeconds) }
}

struct TimelineActualSegmentItem: Equatable {
    let title: String
    let startedAt: Date
    let endedAt: Date?
    let accentColor: UIColor
    let placement: DayTimelineGeometry.ActualPlacement
    var segmentID: UUID { placement.id }
    var isRunning: Bool { endedAt == nil }
}

private func sizeTimePill(_ label: UILabel, maxWidth: CGFloat) -> CGSize {
    let sz = label.sizeThatFits(CGSize(width: max(0, maxWidth), height: .greatestFiniteMagnitude))
    return CGSize(width: min(max(0, maxWidth), ceil(sz.width) + 8), height: ceil(sz.height) + 4)
}

/// A block longer than the screen, whose text stays in sight as it scrolls away.
protocol TimelineScrollingBlock: UICollectionViewCell {
    /// Where the visible part of the block begins.
    var visibleTop: CGFloat { get set }
}

private extension TimelineScrollingBlock {
    /// How far the text goes down to `visibleTop`, but not out of the block.
    func textShift(textBottom: CGFloat) -> CGFloat { min(max(0, visibleTop), max(0, bounds.height - textBottom - 2)) }
}

// MARK: - Plan Block Cell

/// The time, the task and today's step beside a capsule. Side by side with
/// others the capsule becomes a bar and the circle moves below the text.
final class TimelinePlanBlockCell: UICollectionViewCell, TimelineScrollingBlock {
    static let standardCapsuleX: CGFloat = 2
    static let standardCapsuleWidth: CGFloat = 40
    static let standardTrackCenterX: CGFloat = standardCapsuleX + standardCapsuleWidth / 2
    static let standardTextLeading: CGFloat = standardCapsuleX + standardCapsuleWidth + 10
    private static let barSpacing: CGFloat = 4
    private static let maximumNarrowTitleLines = 4
    private static func barWidth(lanes: Int) -> CGFloat { lanes > 2 ? 6 : 8 }

    var onToggleComplete: (() -> Void)?
    var isDragged: ((UUID) -> Bool)?
    var visibleTop: CGFloat = 0 { didSet { if max(0, visibleTop) != max(0, oldValue) { setNeedsLayout() } } }
    private(set) var lineID: UUID?

    private let capsuleView = UIView()
    private let fillView = UIView()
    private let iconView = UIImageView()
    private let metaLabel = UILabel()
    private let titleLabel = UILabel()
    private let noteLabel = UILabel()
    private lazy var textStack = UIStackView(arrangedSubviews: [metaLabel, titleLabel, noteLabel])
    private let checkboxButton = PressableButton()
    private var isNarrow = false
    private var isStacked = false
    private var rangeTexts: [String] = []
    private var startTexts: [String] = []
    private var conflictText: String?
    private var durationText: String?
    private var timeAttributes: [NSAttributedString.Key: Any] = [:]
    private var notes: [NSAttributedString] = []
    private var stepText: String?
    private var textTop: Constraint?
    private var checkboxTop: Constraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .systemBackground
        capsuleView.cornerConfiguration = .capsule()
        iconView.contentMode = .scaleAspectFit
        capsuleView.clipsToBounds = true
        metaLabel.adjustsFontSizeToFitWidth = true
        metaLabel.minimumScaleFactor = 0.7
        titleLabel.numberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textStack.axis = .vertical
        textStack.spacing = 1
        checkboxButton.addAction(UIAction { [weak self] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self?.onToggleComplete?()
        }, for: .primaryActionTriggered)
        capsuleView.isUserInteractionEnabled = false
        capsuleView.addSubview(fillView)
        capsuleView.addSubview(iconView)
        for v in [capsuleView, textStack, checkboxButton] { contentView.addSubview(v) }
        iconView.snp.makeConstraints {
            $0.center.equalToSuperview()
            $0.size.equalTo(24)
        }
        isAccessibilityElement = false
        contentView.isAccessibilityElement = true
        contentView.accessibilityTraits = .button
        contentView.accessibilityHint = AppStrings.localized("timeline.block.accessibilityHint")
        accessibilityElements = [contentView, checkboxButton]
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in cell.updateBorderColor() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override func prepareForReuse() {
        super.prepareForReuse()
        contentView.accessibilityCustomActionsBlock = nil
    }

    /// The system fades the place in the list, where another day has another block.
    override func dragStateDidChange(_ dragState: UICollectionViewCell.DragState) {
        super.dragStateDidChange(dragState)
        if lineID.flatMap({ isDragged?($0) }) != true { alpha = 1 }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layoutIfNeeded()
        fitText(to: CGSize(width: textStack.bounds.width, height: bounds.height - 4 - (isStacked ? Theme.minimumTarget : 0)))
        let checkBottom = isStacked ? textStack.bounds.height + Theme.minimumTarget : Theme.minimumTarget + 2
        let shift = textShift(textBottom: 2 + max(textStack.bounds.height, checkBottom))
        textTop?.update(offset: 2 + shift)
        checkboxTop?.update(offset: min(4, (bounds.height - Theme.minimumTarget) / 2) + shift)
        contentView.layoutIfNeeded()
    }

    /// The title comes first, then when it begins, that it runs into another one, the notes, when it ends, and how long it
    /// is. What does not fit goes from the end. The first line of the title always stays. A block that
    /// has the column for itself keeps its notes and both times.
    private func fitText(to size: CGSize) {
        guard size.width > 0, let titleFont = titleLabel.font, let timeFont = timeAttributes[.font] as? UIFont else { return }
        func width(_ line: String) -> CGFloat { ceil((line as NSString).size(withAttributes: timeAttributes).width) }
        // Without its text, a conflict has a sign before the time.
        let sign = conflictText.flatMap { _ in UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(font: timeFont, scale: .small)) }
        let signWidth = sign.map { ceil($0.size.width) + 4 } ?? 0
        func fitting(_ texts: [String], _ room: CGFloat) -> String? { texts.first { $0.components(separatedBy: "\n").allSatisfy { width($0) <= room } } }
        typealias Time = (text: String, hasSign: Bool)
        // With what follows it, on its line or below it.
        func times(_ texts: [String], _ more: String?) -> [Time] {
            guard let text = fitting(texts, size.width) else { return [] }
            return more.flatMap { more in fitting([text + " · " + more] + (isNarrow ? [text + "\n" + more] : []), size.width) }.map { [($0, false)] } ?? []
        }
        func alone(_ texts: [String]) -> [Time] { fitting(texts, size.width - signWidth).map { [($0, sign != nil)] } ?? [] }
        let options: [Time] = isNarrow
            ? (conflictText == nil ? times(rangeTexts, durationText) + alone(rangeTexts) : times(rangeTexts, conflictText) + times(startTexts, conflictText) + alone(rangeTexts)) + alone(startTexts)
            : times(rangeTexts, conflictText ?? durationText) + alone(rangeTexts)
        // Smaller rather than cut off, or not at all.
        let least: [Time] = (fitting(startTexts, size.width / metaLabel.minimumScaleFactor - signWidth).map { [($0, sign != nil)] } ?? []) + [("", false)]

        // Each begins a line in a narrow block. Only the step goes on below, as a name does.
        let notes = isNarrow ? notes.filter { ceil($0.size().width) <= size.width || $0.string == stepText } : notes
        let separator = NSAttributedString(string: isNarrow ? "\n" : " · ", attributes: timeAttributes.merging([.foregroundColor: UIColor.secondaryLabel]) { $1 })
        noteLabel.numberOfLines = isNarrow ? 0 : 1
        noteLabel.attributedText = notes.reduce(into: NSMutableAttributedString()) { text, note in
            if text.length > 0 { text.append(separator) }
            text.append(note)
        }
        let hasNote = notes.isEmpty == false
        titleLabel.numberOfLines = isNarrow ? Self.maximumNarrowTitleLines : 2
        let titleLine = ceil(titleFont.lineHeight), room = CGSize(width: size.width, height: .greatestFiniteMagnitude)
        let lines = max(1, Int((titleLabel.sizeThatFits(room).height / titleLine).rounded()))
        let noteHeight = noteLabel.sizeThatFits(room).height + 1
        func rows(_ time: Time) -> Int { time.text.isEmpty ? 0 : time.text.components(separatedBy: "\n").count }
        func fits(_ time: Time, _ lines: Int, _ note: Bool) -> Bool {
            CGFloat(rows(time)) * ceil(timeFont.lineHeight) + 1 + CGFloat(lines) * titleLine + (note ? noteHeight : 0) <= size.height
        }
        let withNotes = hasNote ? [true, false] : [false], titles = Array((1 ... lines).reversed())
        let texts = isNarrow ? titles.flatMap { lines in withNotes.map { (lines, $0) } } : withNotes.flatMap { note in titles.map { ($0, note) } }
        let best = texts.lazy.compactMap { text in (options + least).first { fits($0, text.0, text.1) }.map { (time: $0, lines: text.0, note: text.1) } }.first
        let shown = best ?? (time: least[0], lines: 1, note: false)
        let time = NSMutableAttributedString(string: shown.time.text, attributes: timeAttributes)
        if shown.time.hasSign, let sign {
            time.insert(NSAttributedString(string: " ", attributes: timeAttributes), at: 0)
            time.insert(NSAttributedString(attachment: NSTextAttachment(image: sign.withTintColor(Theme.conflict))), at: 0)
        }
        metaLabel.attributedText = time
        metaLabel.numberOfLines = rows(shown.time)
        metaLabel.hide(when: shown.time.text.isEmpty)
        noteLabel.hide(when: shown.note == false)
        titleLabel.numberOfLines = shown.lines
        contentView.layoutIfNeeded()
    }

    /// Both times, the shortest text last, with "AM" or "PM" once where that is enough, and at last below each other.
    private static func rangeTexts(_ interval: DateInterval, inDay range: String) -> [String] {
        let full = [interval.start, interval.end].map { TimeDisplayFormatter.hourMinute($0) }
        let bare = [interval.start, interval.end].map { TimeDisplayFormatter.hourMinute($0, namesHalf: false) }
        let halves = zip(full, bare).map { $0.replacingOccurrences(of: $1, with: "") }
        let short = halves[0] == halves[1] ? (full[0].hasPrefix(bare[0]) ? [bare[0], full[1]] : [full[0], bare[1]]) : full
        let texts = [range, clockText(interval), short.joined(separator: "–")]
        return texts + [range, clockText(interval), bare.joined(separator: "–")].map { $0.replacingOccurrences(of: "–", with: "–\n") }
    }

    private static func clockText(_ interval: DateInterval) -> String {
        [interval.start, interval.end].map { TimeDisplayFormatter.hourMinute($0) }.joined(separator: "–")
    }

    /// Whether a block alone in its column needs two lines for its time.
    static func breaksTime(of interval: DateInterval, columnWidth: CGFloat, _ traits: UITraitCollection) -> Bool {
        let font = Theme.font(.caption1, monospacedDigits: true, compatibleWith: traits)
        return ceil((clockText(interval) as NSString).size(withAttributes: [.font: font]).width) > columnWidth - standardTextLeading - Theme.minimumTarget
    }

    /// Whether the circle of a block side by side with others stands below the text, which would not have the width beside it.
    static func isStacked(_ title: String, lanes: Int, columnWidth: CGFloat, _ traits: UITraitCollection) -> Bool {
        lanes >= 3 || traits.preferredContentSizeCategory.isAccessibilityCategory
            || titleLines(title, lanes: lanes, isStacked: false, columnWidth: columnWidth, narrowTitleFont(traits)) > maximumNarrowTitleLines
    }

    private static func narrowTitleFont(_ traits: UITraitCollection) -> UIFont { Theme.font(.footnote, weight: .semibold, compatibleWith: traits) }

    /// The lines of the name in a block side by side with others.
    private static func titleLines(_ title: String, lanes: Int, isStacked: Bool, columnWidth: CGFloat, _ font: UIFont) -> Int {
        let laneWidth = (columnWidth - CGFloat(lanes - 1) * DayTimelineCollectionViewLayout.planLaneGap) / CGFloat(lanes)
        let paragraph = NSMutableParagraphStyle()
        // As a label breaks it.
        paragraph.lineBreakStrategy = .standard
        let height = (title as NSString).boundingRect(
            with: CGSize(
                width: laneWidth - standardCapsuleX - barWidth(lanes: lanes) - barSpacing - (isStacked ? 0 : Theme.minimumTarget),
                height: .greatestFiniteMagnitude
            ),
            options: .usesLineFragmentOrigin, attributes: [.font: font, .paragraphStyle: paragraph], context: nil
        ).height
        return Int((height / font.lineHeight).rounded())
    }

    /// The whole name, up to the lines that it may have.
    static func titleHeight(_ title: String, lanes: Int, isStacked: Bool, columnWidth: CGFloat, _ traits: UITraitCollection) -> CGFloat {
        let font = narrowTitleFont(traits)
        return CGFloat(min(titleLines(title, lanes: lanes, isStacked: isStacked, columnWidth: columnWidth, font), maximumNarrowTitleLines)) * ceil(font.lineHeight)
    }

    func setCheckboxHidden(_ hidden: Bool) { checkboxButton.isHidden = hidden }

    private func updateBorderColor() { capsuleView.layer.borderColor = Theme.runningTime.resolvedColor(with: traitCollection).cgColor }

    func configure(item: TimelinePlanBlockItem, isSelectedForResize: Bool) {
        lineID = item.lineID
        let p = item.presentation
        let (lanes, narrow) = (item.placement.laneCount, item.placement.isNarrowConflict)
        isNarrow = narrow
        isStacked = narrow && item.isStacked
        checkboxTop = nil
        let style: UIFont.TextStyle = .caption1

        // While it runs the color comes down from the top.
        let progress = item.progress ?? 1
        capsuleView.backgroundColor = item.isRunning ? .systemGray5 : .clear
        fillView.backgroundColor = p.isCompleted ? p.accentColor.withAlphaComponent(0.42) : p.accentColor
        fillView.snp.remakeConstraints {
            $0.top.horizontalEdges.equalToSuperview()
            $0.height.equalToSuperview().multipliedBy(progress)
        }
        iconView.tintColor = progress > 0.5 ? .onTaskColor : p.accentColor
        capsuleView.layer.borderWidth = item.isRunning ? 2 : 0
        updateBorderColor()
        iconView.isHidden = narrow
        iconView.image = UIImage(systemName: p.symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))

        let interval = item.placement.fullInterval
        rangeTexts = Self.rangeTexts(interval, inDay: item.timeRangeText)
        startTexts = [
            String(item.timeRangeText.prefix { $0 != "–" }), TimeDisplayFormatter.hourMinute(interval.start), TimeDisplayFormatter.hourMinute(interval.start, namesHalf: false),
        ]
        conflictText = item.isConflicting ? AppStrings.localized("timeline.conflict") : nil
        // "Yesterday" or "tomorrow" takes the place of it.
        durationText = rangeTexts[0] == rangeTexts[1] ? item.durationText : nil
        timeAttributes = [
            .font: Theme.font(style, weight: item.isConflicting ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection),
            .foregroundColor: item.isConflicting ? Theme.conflict : UIColor.secondaryLabel,
        ]
        metaLabel.font = timeAttributes[.font] as? UIFont
        let titleStyle: UIFont.TextStyle = narrow ? .footnote : .subheadline
        titleLabel.attributedText = .strikethrough(p.title, completed: p.isCompleted && p.stepText == nil, font: Theme.font(titleStyle, weight: .semibold, compatibleWith: traitCollection), color: p.isCompleted ? .secondaryLabel : .label)
        let noteFont = Theme.font(style, compatibleWith: traitCollection)
        stepText = p.stepText
        notes = [
            item.isRunning ? NSAttributedString(string: AppStrings.running, attributes: [.font: Theme.font(style, weight: .semibold, compatibleWith: traitCollection), .foregroundColor: Theme.runningTime]) : nil,
            p.due.map { TimelineLinePresentation.Due.flagged($0.text, font: noteFont, color: $0.color) },
            // With a step of its own the day has only that step done, not the task.
            p.stepText.map { .strikethrough($0, completed: p.isCompleted, font: noteFont, color: .secondaryLabel) },
            // A narrow block has no line to spare for it.
            narrow ? nil : p.parentPath.map { NSAttributedString(string: $0, attributes: [.font: noteFont, .foregroundColor: UIColor.secondaryLabel]) },
        ].compactMap(\.self)

        capsuleView.snp.remakeConstraints {
            $0.leading.equalToSuperview().offset(Self.standardCapsuleX)
            $0.verticalEdges.equalToSuperview().inset(2)
            $0.width.equalTo(narrow ? Self.barWidth(lanes: lanes) : Self.standardCapsuleWidth)
        }
        checkboxButton.snp.remakeConstraints {
            $0.size.equalTo(Theme.minimumTarget)
            if isStacked {
                // Its circle stands clear of the bar.
                $0.leading.equalToSuperview().offset(4)
                $0.top.equalTo(textStack.snp.bottom)
            } else {
                $0.trailing.equalToSuperview()
                checkboxTop = $0.top.equalToSuperview().offset(4).constraint
            }
        }
        textStack.snp.remakeConstraints {
            textTop = $0.top.equalToSuperview().offset(2).constraint
            if narrow { $0.leading.equalTo(capsuleView.snp.trailing).offset(Self.barSpacing) } else { $0.leading.equalToSuperview().offset(Self.standardTextLeading) }
            if isStacked { $0.trailing.equalToSuperview() } else { $0.trailing.equalTo(checkboxButton.snp.leading) }
            $0.bottom.lessThanOrEqualToSuperview().inset(isStacked ? Theme.minimumTarget : 2)
        }

        var check = UIButton.Configuration.bare
        check.image = UIImage(systemName: p.isCompleted ? "checkmark.circle.fill" : p.canComplete ? "circle" : "circle.dashed", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22))
        check.baseForegroundColor = p.isCompleted ? p.accentColor.withAlphaComponent(0.75) : p.accentColor
        checkboxButton.configuration = check
        checkboxButton.isHidden = isSelectedForResize
        checkboxButton.accessibilityLabel = p.title
        checkboxButton.accessibilityValue = AppStrings.localized(p.isCompleted ? "editor.checklist.state.completed" : "editor.checklist.state.incomplete")
        checkboxButton.accessibilityHint = AppStrings.localized(p.isCompleted ? "editor.checklist.action.markIncomplete" : "editor.checklist.action.markComplete")
        checkboxButton.accessibilityIdentifier = "timeline.plan.check.\(item.lineID.uuidString)"

        accessibilityIdentifier = "timeline.plan.block.\(item.lineID.uuidString)"
        contentView.accessibilityLabel = [
            p.title, "\(item.timeRangeText) · \(item.durationText)", p.due?.text, p.stepText, p.parentPath,
            item.isConflicting ? AppStrings.localized("timeline.conflict") : nil,
            item.isRunning ? AppStrings.running : nil,
            p.isCompleted ? AppStrings.localized("editor.checklist.state.completed") : nil,
        ].compactMap(\.self).joined(separator: ", ")
        // The new constraints begin at the top again.
        setNeedsLayout()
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
        isAccessibilityElement = gap.showsLabel
        label.font = Theme.font(isPlanGap ? .caption1 : .caption2, compatibleWith: traitCollection)
        label.numberOfLines = isPlanGap ? 1 : 2
        label.text = gap.showsLabel ? String(format: AppStrings.localized(isPlanGap ? "timeline.gap.freeFormat" : "timeline.actual.untrackedFormat"), DurationFormatter.compact(gap.interval.wholeSeconds)) : nil
        accessibilityLabel = label.text
        accessibilityTraits = .button
        accessibilityHint = AppStrings.localized(isPlanGap ? "timeline.gap.accessibilityHint" : "timeline.actual.untrackedHint")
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
        label.isHidden = label.text == nil || bounds.height < pillH + 4 || maxW < 36
        if !label.isHidden { label.frame = CGRect(x: textX, y: min((bounds.height - pillH) / 2, 12), width: min(maxW, ceil(size.width) + 8), height: pillH) }
    }
}

// MARK: - Actual Segment Cell

final class TimelineActualSegmentCell: UICollectionViewCell, TimelineScrollingBlock {
    var visibleTop: CGFloat = 0 { didSet { if max(0, visibleTop) != max(0, oldValue) { setNeedsLayout() } } }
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
        titleLabel.numberOfLines = 0
        runningDot.backgroundColor = Theme.runningTime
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
        titleLabel.font = Self.titleFont(traitCollection)
        titleLabel.text = item.title
        solidBar.backgroundColor = item.accentColor
        contentView.backgroundColor = UIColor { item.accentColor.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.22 : 0.12) }
        elapsedLabel.font = Theme.font(.caption2, weight: isRunning ? .semibold : .regular, monospacedDigits: true, compatibleWith: traitCollection)
        elapsedLabel.textColor = isRunning ? Theme.runningTime : .secondaryLabel
        // A clock shrinks, a duration wraps.
        elapsedLabel.numberOfLines = isRunning ? 1 : 0
        elapsedLabel.adjustsFontSizeToFitWidth = isRunning
        elapsedLabel.minimumScaleFactor = isRunning ? 0.8 : 0
        elapsedLabel.configure(startedAt: item.startedAt, endedAt: item.endedAt)
        let start = TimeDisplayFormatter.hourMinute(item.placement.interval.start)
        let end = TimeDisplayFormatter.hourMinute(item.placement.interval.end)
        accessibilityTraits = isRunning ? [.button, .updatesFrequently] : .button
        accessibilityLabel = item.title
        accessibilityValue = isRunning ? "\(start)–\(AppStrings.running)" : "\(start)–\(end), \(DurationFormatter.compact(item.placement.interval.wholeSeconds))"
        accessibilityIdentifier = "timeline.actual.\(item.segmentID.uuidString)"
        setNeedsLayout()
    }

    private static func metrics(width: CGFloat, laneCount: Int) -> (bar: CGFloat, textX: CGFloat, textWidth: CGFloat, isNarrow: Bool) {
        let bar: CGFloat = laneCount > 1 ? 4 : 5
        let isNarrow = width < 56
        let x = bar + (isNarrow ? 3 : 5)
        return (bar, x, max(0, width - x - (isNarrow ? 1 : 4)), isNarrow)
    }

    private static func titleFont(_ traits: UITraitCollection) -> UIFont { Theme.font(.caption1, weight: .medium, compatibleWith: traits) }

    /// The whole name and the time below it, however short the record.
    static func minimumHeight(
        title: String, startedAt: Date, endedAt: Date?, width: CGFloat, laneCount: Int, traits: UITraitCollection
    ) -> CGFloat {
        let m = metrics(width: width, laneCount: laneCount)
        func height(_ text: String, _ font: UIFont) -> CGFloat {
            ceil((text as NSString).boundingRect(
                with: CGSize(width: m.textWidth, height: .greatestFiniteMagnitude),
                options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil
            ).height)
        }
        let timeFont = Theme.font(.caption2, monospacedDigits: true, compatibleWith: traits)
        let time = endedAt == nil ? " " : ElapsedTimeLabel.formattedText(startedAt: startedAt, endedAt: endedAt)
        // The cell is a point shorter at both ends.
        return height(title, titleFont(traits)) + (m.isNarrow ? 8 : height(time, timeFont) + 1) + 8
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        guard b.width > 0 else { return }
        let (barW, x, w, isNarrow) = Self.metrics(width: b.width, laneCount: laneCount)
        solidBar.frame = CGRect(x: 0, y: 0, width: barW, height: b.height)
        solidBar.layer.cornerRadius = barW / 2
        let durH = isRunning ? ceil(elapsedLabel.font.lineHeight)
            : ceil(elapsedLabel.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height)
        runningDot.isHidden = !isRunning || !isNarrow
        elapsedLabel.isHidden = isNarrow
        // Without room for the time the dot says that it runs.
        titleLabel.frame = CGRect(x: x, y: 3, width: w, height: min(titleLabel.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height, b.height - 6))
        if elapsedLabel.isHidden {
            runningDot.frame = CGRect(x: x, y: titleLabel.frame.maxY + 2, width: 6, height: 6)
        } else {
            elapsedLabel.frame = CGRect(x: x, y: titleLabel.frame.maxY + 1, width: w, height: durH)
        }
        let shift = textShift(textBottom: (isNarrow ? runningDot : elapsedLabel).frame.maxY)
        for view in [titleLabel, runningDot, elapsedLabel] { view.frame.origin.y += shift }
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
        // Below the hint of an empty day.
        layer.zPosition = isNow ? 0 : -2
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
            let sz = sizeTimePill(label, maxWidth: dotView.frame.minX - 4)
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
    private let boxLayer = CAShapeLayer()
    private let tags = [UILabel(), UILabel()]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.zPosition = 70
        boxLayer.lineWidth = 1.5
        boxLayer.lineDashPattern = [5, 4]
        layer.addSublayer(boxLayer)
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

    func show(interval: DateInterval, geometry: DayTimelineGeometry, layout: DayTimelineCollectionViewLayout, contentSize: CGSize, isConflicting: Bool, cardLeftX: CGFloat? = nil) {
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

        let boxRect = CGRect(x: plan.x, y: startY, width: plan.width, height: max(4, endY - startY))
        // A layer of its own would fade in from black.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        boxLayer.fillColor = color.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.22 : 0.14).cgColor
        boxLayer.strokeColor = color.cgColor
        boxLayer.path = UIBezierPath(roundedRect: boxRect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 10).cgPath
        CATransaction.commit()

        let sizes = zip(tags, [interval.start, interval.end]).map { tag, date -> CGSize in
            (tag.font, tag.backgroundColor, tag.text) = (font, color, TimeDisplayFormatter.hourMinute(date))
            return sizeTimePill(tag, maxWidth: gutterW - 6)
        }
        let (pillH, maxW) = (max(sizes[0].height, sizes[1].height), max(sizes[0].width, sizes[1].width))
        let placeRight = cardLeftX.map { $0 < gutterW } ?? false
        let rightX = plan.x + plan.width + 4
        let midY = (startY + endY) / 2
        let ys = (endY - startY < pillH + 3) ? [midY - pillH / 2 - 1.5, midY + pillH / 2 + 1.5] : [startY, endY]
        for (i, tag) in tags.enumerated() {
            let x = !placeRight ? (gutterW - sizes[i].width - 4) : (rightX + maxW <= contentSize.width - 4 ? rightX : contentSize.width - sizes[i].width - 4)
            tag.frame = CGRect(x: x, y: ys[i] - sizes[i].height / 2, width: sizes[i].width, height: sizes[i].height)
            tag.layer.cornerRadius = sizes[i].height / 2
        }
        isHidden = false
    }
}

final class TimelineResizeOverlayView: UIView, UIGestureRecognizerDelegate {
    enum Edge { case top, bottom }

    /// Measured from Apple Calendar's event resize handles (58×58pt centered on each knob).
    private static let handleHitSize: CGFloat = 58

    var onResize: ((Edge, UIGestureRecognizer.State, CGFloat) -> Void)?
    private let knobs: [(edge: Edge, dot: CALayer)] = [(.top, CALayer()), (.bottom, CALayer())]
    private var edges: Set<Edge> = []
    private var activeEdge: Edge?
    private var touchDownY: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        isHidden = true
        layer.zPosition = 60
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        for (_, dot) in knobs {
            dot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
            dot.cornerRadius = 6
            dot.borderWidth = 2.5
            layer.addSublayer(dot)
        }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.delegate = self
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func show(blockFrame: CGRect, accentColor: UIColor, showsTop: Bool, showsBottom: Bool) {
        let color = accentColor.resolvedColor(with: traitCollection).cgColor
        let background = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        frame = blockFrame
        edges = Set((showsTop ? [.top] : []) + (showsBottom ? [.bottom] : []))
        layer.borderColor = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = min(14, bounds.width * 0.2)
        for (edge, dot) in knobs {
            dot.position = edge == .top ? CGPoint(x: bounds.width - inset, y: 0) : CGPoint(x: inset, y: bounds.height)
            dot.backgroundColor = background
            dot.borderColor = color
        }
        CATransaction.commit()
        setChromeVisible(true)
        isHidden = false
    }

    func setChromeVisible(_ visible: Bool) {
        layer.borderWidth = visible ? 2 : 0
        for (edge, dot) in knobs { dot.isHidden = !visible || !edges.contains(edge) }
    }

    /// The nearer one where both reach, on a short block.
    private func edge(at point: CGPoint) -> Edge? {
        let reach = Self.handleHitSize / 2
        func distance(_ dot: CALayer) -> CGPoint { CGPoint(x: abs(point.x - dot.position.x), y: abs(point.y - dot.position.y)) }
        return knobs
            .filter { edges.contains($0.edge) && distance($0.dot).x <= reach && distance($0.dot).y <= reach }
            .min { hypot(distance($0.dot).x, distance($0.dot).y) < hypot(distance($1.dot).x, distance($1.dot).y) }?.edge
    }

    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool { edge(at: point) != nil }
    func hitsHandle(atSuperviewPoint pt: CGPoint) -> Bool { !isHidden && edge(at: convert(pt, from: superview)) != nil }
    func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other.view === superview }

    /// A recognizer begins a little after the touch, and a quick finger is on its way by then.
    func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard activeEdge == nil else { return false }
        activeEdge = edge(at: touch.location(in: self))
        touchDownY = touch.location(in: superview).y
        return activeEdge != nil
    }

    @objc private func handleDrag(_ press: UILongPressGestureRecognizer) {
        guard let activeEdge else { return }
        onResize?(activeEdge, press.state, press.location(in: superview).y - touchDownY)
        if [.ended, .cancelled, .failed].contains(press.state) { self.activeEdge = nil }
    }
}
