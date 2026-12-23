import UIKit

/// Edits the instructions of one AI feature and shows what is always sent
/// with them.
final class LLMPromptEditorViewController: EditorViewController {
    private enum Reference: String {
        case effectiveRequest
        case fixedRules
        case allowedVisuals
    }

    private let context: SceneContext
    private let kind: LLMPromptKind
    private let reasoningEffort: LLMReasoningEffort
    private let initialInstructions: String
    private var draft: String
    private var isPreviewing = false
    private var expanded: Set<Reference> = []
    private var chevrons: [Reference: UIImageView] = [:]

    init(
        context: SceneContext,
        kind: LLMPromptKind,
        instructions: String,
        reasoningEffort: LLMReasoningEffort
    ) {
        self.context = context
        self.kind = kind
        self.reasoningEffort = reasoningEffort
        initialInstructions = AppPreferenceValueSanitizer.llmPromptInstructions(instructions, for: kind)
        draft = initialInstructions
        super.init()
        title = AppStrings.localized(kind.settingsEditorTitleKey)
    }

    /// The draft as it would be saved.
    private var normalizedDraft: String {
        AppPreferenceValueSanitizer.llmPromptInstructions(draft, for: kind)
    }

    override var identifierPrefix: String? {
        kind.settingsAccessibilityID
    }

    override var hasUnsavedChanges: Bool {
        normalizedDraft != initialInstructions
    }

    override var canSave: Bool {
        hasUnsavedChanges
    }

    override func save() {
        let saved: Void? = context.feedbackRouter.perform {
            try context.store.setLLMPromptInstructions(normalizedDraft, for: kind)
        }
        if saved != nil { dismiss(animated: true) }
    }

    override func makeSections() -> [ListSection] {
        [
            ListSection(
                id: "instructions",
                header: AppStrings.localized(kind.settingsTitleKey),
                footer: [kind.settingsFooterKey, "settings.llm.prompt.footer"]
                    .map(AppStrings.localized).joined(separator: "\n\n"),
                rows: instructionRows
            ),
            ListSection(
                id: "contract",
                header: AppStrings.localized("settings.llm.prompt.contractSection"),
                rows: referenceRows(.effectiveRequest) { id in
                    .markdown(id: id, text: kind.effectiveRequestDisclosure(reasoningEffort: reasoningEffort))
                } + referenceRows(.fixedRules) { id in
                    .message(
                        id: id,
                        text: kind.fixedResponseContract,
                        symbol: nil,
                        color: .secondaryLabel
                    )
                } + referenceRows(.allowedVisuals, content: allowedVisualsRow)
            ),
        ]
    }

    private var instructionRows: [ListRow] {
        let identifier = kind.settingsAccessibilityID
        var rows = [modeRow]
        if isPreviewing {
            rows.append(.markdown(id: "preview", text: draft, identifier: "\(identifier).preview"))
        } else {
            rows.append(.textView(
                id: "editor",
                text: draft,
                minimumHeight: 220,
                identifier: "\(identifier).editor",
                accessibilityLabel: AppStrings.localized(kind.settingsTitleKey)
            ) { [weak self] text in
                self?.draft = text
                self?.reload()
            })
        }
        rows.append(.button(
            id: "restoreDefault",
            title: AppStrings.localized("settings.llm.prompt.restoreDefault"),
            symbol: "arrow.counterclockwise",
            isEnabled: draft != kind.defaultInstructions,
            identifier: "\(identifier).restoreDefault"
        ) { [weak self] in
            guard let self else { return }
            draft = kind.defaultInstructions
            reload()
        })
        return rows
    }

    private var modeRow: ListRow {
        let identifier = "\(kind.settingsAccessibilityID).mode"
        let isPreviewing = isPreviewing
        return ListRow(id: "mode", content: isPreviewing, configuration: { [weak self] _ in
            ViewConfiguration(minimumHeight: Theme.minimumTarget, make: {
                UISegmentedControl(items: [AppStrings.edit, AppStrings.localized("task.notes.preview")])
            }, update: { control in
                control.accessibilityIdentifier = identifier
                control.selectedSegmentIndex = isPreviewing ? 1 : 0
                control.onlyAction(for: .valueChanged) { [weak control] in
                    self?.isPreviewing = control?.selectedSegmentIndex == 1
                    self?.reload()
                }
            })
        })
    }

    /// A row that shows or hides the read-only `content` below it.
    private func referenceRows(_ reference: Reference, content: (String) -> ListRow) -> [ListRow] {
        let isExpanded = expanded.contains(reference)
        var row = ListRow.text(
            id: reference.rawValue,
            title: AppStrings.localized("settings.llm.prompt.\(reference.rawValue)"),
            identifier: "\(kind.settingsAccessibilityID).\(reference.rawValue)"
        ) { [weak self] in
            self?.toggle(reference)
        }
        row.isExpanded = isExpanded
        row.content = [row.content, isExpanded] as [AnyHashable?]
        row.accessories = [
            .customView(configuration: .init(customView: chevron(for: reference), placement: .trailing())),
        ]
        return isExpanded ? [row, content("\(reference.rawValue).content")] : [row]
    }

    /// Kept across updates, so that it turns instead of being replaced.
    private func chevron(for reference: Reference) -> UIImageView {
        if let chevron = chevrons[reference] { return chevron }
        let chevron = UIImageView(image: UIImage(
            systemName: "chevron.forward",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        ))
        chevron.tintColor = .tertiaryLabel
        chevrons[reference] = chevron
        return chevron
    }

    private func toggle(_ reference: Reference) {
        expanded.formSymmetricDifference([reference])
        let chevron = chevron(for: reference)
        let quarterTurn: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -.pi / 2 : .pi / 2
        Motion.animate(chevron) { [self] in
            chevron.transform = expanded.contains(reference) ? CGAffineTransform(rotationAngle: quarterTurn) : .identity
        }
        reload()
    }

    private func allowedVisualsRow(id: String) -> ListRow {
        ListRow(id: id, content: id, configuration: { _ in
            ViewConfiguration<UILabel> { label in
                let text = NSMutableAttributedString()
                let symbols = SymbolCatalog.curatedSymbols.map { ($0, UIColor.label) }
                let colors = TaskColorPalette.hexValues.map { ("circle.fill", UIColor(hex: $0) ?? .label) }
                for (symbol, color) in symbols + colors {
                    guard let image = UIImage(systemName: symbol) else { continue }
                    let attachment = NSTextAttachment(image: image.withTintColor(color))
                    text.append(NSAttributedString(attachment: attachment))
                    text.append(NSAttributedString(string: "   "))
                }
                let spacing = NSMutableParagraphStyle()
                spacing.lineSpacing = 8
                text.addAttributes(
                    [.font: UIFont.preferredFont(forTextStyle: .title3), .paragraphStyle: spacing],
                    range: NSRange(location: 0, length: text.length)
                )
                label.numberOfLines = 0
                label.attributedText = text
                label.accessibilityLabel = ListFormatter.localizedString(
                    byJoining: SymbolCatalog.curatedSymbols
                        + TaskColorPalette.hexValues.map { TaskColorPalette.accessibilityName(for: $0) }
                )
            }
        })
    }
}
