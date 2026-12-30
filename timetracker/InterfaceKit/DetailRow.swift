import UIKit

/// A read-only fact in a list: icon, title and supporting lines on the leading
/// side, a value on the trailing one. The value moves below at accessibility
/// text sizes.
struct DetailRow: Hashable {
    struct Icon: Hashable {
        let symbol: String
        let tint: UIColor
    }

    enum Line: Hashable {
        case caption(String)
        case body(String)
        case strong(String)
        /// Text with its own styling, such as a before and after.
        case attributed(NSAttributedString)

        var text: String {
            switch self {
            case let .caption(text), let .body(text), let .strong(text): text
            case let .attributed(text): text.string
            }
        }
    }

    struct Progress: Hashable {
        let fraction: Double
        let tint: UIColor
    }

    /// Replaces what VoiceOver derives from the title, lines and value.
    struct Spoken: Hashable {
        let label: String
        let value: String
    }

    var icon: Icon?
    var title: String
    var lines: [Line] = []
    var progress: Progress?
    var value: String?
    /// Orders the value, so that a change rolls the way the number went.
    var amount: Int?
    var isValueProminent = false
    var valueCaption: String?
    var spoken: Spoken?
}

extension ListRow {
    static func detail(
        id: String,
        _ detail: DetailRow,
        showsDisclosure: Bool = false,
        accessory: UICellAccessory? = nil,
        hint: String? = nil,
        minimumHeight: CGFloat = Theme.minimumTarget,
        onSelect: (() -> Void)? = nil
    ) -> ListRow {
        var row = ListRow(
            id: id,
            content: [detail, hint, onSelect != nil] as [AnyHashable],
            configuration: { _ in
                ViewConfiguration<DetailRowView>(minimumHeight: minimumHeight) { view in
                    view.configure(detail, id: id)
                    view.accessibilityHint = hint
                    view.accessibilityTraits = onSelect == nil ? .staticText : .button
                }
            },
            onSelect: onSelect
        )
        if let accessory { row.accessories = [accessory] }
        if showsDisclosure { row.accessories = [.disclosureIndicator()] }
        return row
    }

    static func forecast(
        of task: TaskNode,
        _ rollup: TaskRollup,
        showsDisclosure: Bool = false,
        onSelect: @escaping () -> Void
    ) -> ListRow {
        let visual = TaskVisualPresentation(iconName: task.iconName, colorHex: task.colorHex)
        let tint = UIColor.task(hex: visual.colorHex) ?? .systemBlue
        let days = rollup.projectedDays == nil ? nil : rollup.projectedDaysDisplayText
        return .detail(
            id: "forecast.\(task.id)",
            DetailRow(
                icon: .init(symbol: visual.symbolName, tint: tint),
                title: task.title,
                lines: [.caption([rollup.remainingDisplayText, days].compactMap(\.self).joined(separator: " · "))],
                progress: .init(fraction: rollup.completionFraction, tint: tint)
            ),
            showsDisclosure: showsDisclosure,
            hint: AppStrings.localized("tasks.openDetail"),
            onSelect: onSelect
        )
    }
}

final class DetailRowView: UIView {
    private let stack = UIStackView()
    private let leading = UIStackView()
    private let texts = UIStackView()
    private let values = UIStackView()
    private let icon = IconView()
    private let titleLabel = UILabel()
    private let progressView = UIProgressView()
    private let rollingValue = RollingLabel()
    private var valueLabel: UILabel {
        rollingValue.label
    }

    private var lineLabels: [UILabel] = []
    private let captionLabel = UILabel()
    private var detail: DetailRow?
    private var id: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        titleLabel.font = Theme.font(.body, weight: .medium)
        captionLabel.font = .preferredFont(forTextStyle: .caption1)
        captionLabel.textColor = .secondaryLabel
        for label in [titleLabel, valueLabel, captionLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        for label in [valueLabel, captionLabel] {
            // They share a width: the longer of the two must win over the
            // shorter one's wish to stay narrow.
            label.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
            label.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        }

        texts.axis = .vertical
        texts.spacing = 3
        for view in [titleLabel, progressView] { texts.addArrangedSubview(view) }
        values.axis = .vertical
        values.spacing = 2
        for view in [rollingValue, captionLabel] { values.addArrangedSubview(view) }
        leading.spacing = 12
        leading.alignment = .top
        for view in [icon, texts] { leading.addArrangedSubview(view) }
        stack.spacing = 12
        for view in [leading, values] { stack.addArrangedSubview(view) }
        stack.pin(to: self)
        updateAxis()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.updateAxis() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Only a change of the same item is animated: a list also uses the view
    /// again for another `id`.
    func configure(_ detail: DetailRow, id: String? = nil) {
        let isSameItem = id == self.id
        self.id = id
        guard detail != self.detail else { return }
        let previousAmount = isSameItem ? self.detail?.amount : nil
        self.detail = detail
        icon.hide(when: detail.icon == nil)
        if let shown = detail.icon { icon.configure(symbol: shown.symbol, tint: shown.tint) }
        titleLabel.text = detail.title
        leading.alignment = detail.lines.isEmpty && detail.progress == nil ? .center : .top
        show(detail.lines, animated: isSameItem)
        progressView.hide(when: detail.progress == nil)
        if let progress = detail.progress {
            progressView.setProgress(Float(progress.fraction), animated: isSameItem && UIView.areAnimationsEnabled)
            progressView.progressTintColor = progress.tint
        }
        valueLabel.font = detail.isValueProminent
            ? Theme.font(.title3, weight: .semibold, monospacedDigits: true)
            : Theme.font(.body, monospacedDigits: true)
        if let amount = detail.amount, let previousAmount, let value = detail.value {
            valueLabel.setText(value, isIncrease: amount > previousAmount)
        } else {
            valueLabel.text = detail.value
        }
        rollingValue.hide(when: detail.value == nil)
        captionLabel.text = detail.valueCaption
        captionLabel.hide(when: detail.valueCaption == nil)
        values.hide(when: detail.value == nil && detail.valueCaption == nil)

        accessibilityLabel = detail.spoken?.label
            ?? ([detail.title] + detail.lines.map(\.text)).joined(separator: ", ")
        accessibilityValue = detail.spoken?.value
            ?? [detail.value, detail.valueCaption].compactMap(\.self).joined(separator: ", ")
    }

    /// Lines keep their labels, so that only their text changes.
    private func show(_ lines: [DetailRow.Line], animated: Bool) {
        func change(_ label: UILabel, _ changes: @escaping () -> Void) {
            if animated { Motion.crossfade(label, changes) } else { changes() }
        }
        for line in lines.dropFirst(lineLabels.count) {
            let label = UILabel()
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            Self.style(label, for: line)
            label.text = line.text
            lineLabels.append(label)
            texts.insertInPlace(label, at: lineLabels.count)
        }
        for (index, label) in lineLabels.enumerated() {
            label.hide(when: index >= lines.count)
            guard index < lines.count else { continue }
            if case let .attributed(text) = lines[index] {
                change(label) { label.attributedText = text }
                continue
            }
            Self.style(label, for: lines[index])
            guard label.text != lines[index].text else { continue }
            change(label) { label.text = lines[index].text }
        }
    }

    private static func style(_ label: UILabel, for line: DetailRow.Line) {
        switch line {
        case .caption:
            label.font = Theme.font(.caption1, monospacedDigits: true)
            label.textColor = .secondaryLabel
        case .body:
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.textColor = .secondaryLabel
        case .strong:
            label.font = Theme.font(.headline, weight: .semibold, monospacedDigits: true)
            label.textColor = .label
        case .attributed:
            break
        }
    }

    private func updateAxis() {
        let stacks = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        stack.axis = stacks ? .vertical : .horizontal
        stack.alignment = stacks ? .fill : .center
        for label in [valueLabel, captionLabel] {
            label.textAlignment = stacks ? .natural : .right
            // Beside the title the value keeps its width and the title wraps.
            label.numberOfLines = stacks ? 0 : 1
        }
    }
}
