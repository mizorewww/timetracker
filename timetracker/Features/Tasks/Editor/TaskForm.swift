import SnapKit
import UIKit

/// The editable parts of a task as list sections over a `TaskEditorSession`.
/// The new-task sheet and the task detail page show the same ones.
final class TaskForm {
    private let context: SceneContext
    private let session: TaskEditorSession
    private unowned let page: ListViewController
    private var isEditingNotes: Bool
    private var hasEditedTitle = false
    /// Runs when an edit is complete: a field lost focus or a symbol was picked.
    var onCommit: () -> Void = {}

    private var store: TimeTrackerStore {
        context.store
    }

    private var draft: TaskEditorDraft {
        get { session.draft }
        set { session.draft = newValue }
    }

    init(context: SceneContext, session: TaskEditorSession, page: ListViewController) {
        self.context = context
        self.session = session
        self.page = page
        isEditingNotes = session.draft.taskID == nil
    }

    /// The sections of the new-task sheet.
    func sections() -> [ListSection] {
        [
            infoSection(titleRows), planSection, quantitySection, recurrenceSection, checklistSection, notesSection,
        ]
    }

    func openSymbolPicker() {
        page.view.endEditing(true)
        page.show(SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) { [self] in
            draft.iconName = $0
            draft.colorHex = $1
            onCommit()
        }, sender: nil)
    }

    // MARK: - Info

    /// The title field of the new-task sheet; the detail page shows the title in
    /// its header.
    private var titleRows: [ListRow] {
        var rows = [ListRow.textField(
            id: "title",
            text: draft.title,
            placeholder: AppStrings.localized("editor.task.name"),
            identifier: "task.editor.title.field"
        ) { [self] in
            hasEditedTitle = true
            draft.title = $0
        }]
        if hasEditedTitle, let titleErrorRow { rows.append(titleErrorRow) }
        return rows
    }

    var titleErrorRow: ListRow? {
        session.titleError.map {
            .message(id: "title.error", text: $0.localizedDescription, identifier: "task.editor.title.error")
        }
    }

    func infoSection(_ rows: [ListRow] = []) -> ListSection {
        let parent = draft.parentID.flatMap(store.task(for:))
        let blocker = draft.taskID.flatMap(store.task(for:)).flatMap(store.parentChangeBlocker(for:))
        var rows = rows + [parentRow(isEnabled: blocker == nil)]
        if draft.parentID == nil { rows.append(categoryRow) }
        rows.append(.symbolPicker(
            id: "symbol",
            symbolName: draft.iconName,
            colorHex: draft.colorHex,
            identifier: "symbol.picker.open.task"
        ) { [self] in openSymbolPicker() })

        let inheritedCategory = parent.flatMap(store.effectiveCategory(for:)).map {
            String(format: AppStrings.localized("taskCategory.inherited"), $0.title)
        }
        let lock = blocker.map {
            AppStrings.localized($0 == .archived ? "task.parent.archivedLocked" : "task.parent.unavailableLocked")
        }
        let hints = [inheritedCategory, lock].compactMap(\.self)
        return ListSection(
            id: "info",
            header: AppStrings.localized("editor.task.info"),
            footer: hints.isEmpty ? nil : hints.joined(separator: "\n"),
            rows: rows
        )
    }

    private func parentRow(isEnabled: Bool) -> ListRow {
        let value: String = if draft.parentID == nil {
            AppStrings.localized("editor.task.rootLevel")
        } else if let parent = session.parentCandidates.first(where: { $0.id == draft.parentID }) {
            store.isTaskVisible(parent) ? parent.title : String.localizedStringWithFormat(
                AppStrings.localized("task.parent.currentUnavailableFormat"), parent.title
            )
        } else {
            // The parent has not synced yet.
            AppStrings.localized("task.parent.currentMissing")
        }
        return .text(
            id: "parent",
            title: AppStrings.localized("editor.task.parent"),
            value: value,
            showsDisclosure: isEnabled,
            identifier: "task.editor.parent",
            onSelect: isEnabled ? { [self] in openParentPicker() } : nil
        )
    }

    private func openParentPicker() {
        page.view.endEditing(true)
        // Keeps the page while the picker is open, even when a deletion elsewhere closes both.
        let choose = { [self, page] (parentID: UUID?) in
            draft.parentID = parentID
            onCommit()
            page.navigationController?.popToViewController(page, animated: true)
        }
        let mode = TaskHierarchyPickerMode.singleSelection(
            selectedTaskID: draft.parentID,
            context: .taskParent(candidateIDs: Set(session.parentCandidates.map(\.id)))
        )
        page.show(TaskPickerViewController(
            context: context,
            mode: mode,
            showsCancel: false,
            onSelectNone: { choose(nil) },
            onSelect: { choose($0) }
        ), sender: nil)
    }

    private var categoryRow: ListRow {
        let none: (value: UUID?, title: String) = (nil, AppStrings.localized("taskCategory.uncategorized"))
        return .picker(
            id: "category",
            title: AppStrings.localized("taskCategory.title"),
            options: [none] + store.taskCategories.map { ($0.id, $0.title) },
            selection: draft.categoryID,
            identifier: "task.editor.category"
        ) { [self] in draft.categoryID = $0 }
    }

    // MARK: - Plan

    var planSection: ListSection {
        var rows: [ListRow] = [
            .numberField(
                id: "estimate",
                title: AppStrings.localized("editor.task.estimateMinutes"),
                value: draft.estimatedMinutes ?? 0,
                placeholder: AppStrings.localized("editor.task.notSet"),
                maximumDigits: 3,
                identifier: "task.editor.estimate",
                onChange: { [self] in
                    draft.estimatedMinutes = $0 == 0 ? nil : min($0, TaskEstimatePolicy.minuteRange.upperBound)
                },
                onEndEditing: onCommit
            ),
            .toggle(
                id: "due.toggle",
                title: AppStrings.localized("editor.task.setDue"),
                isOn: draft.hasDueDate,
                identifier: "task.editor.due.toggle"
            ) { [self] isOn in
                draft.hasDueDate = isOn
                if isOn, draft.dueAt < Date() { draft.dueAt = Self.defaultDueDate }
            },
        ]
        if draft.hasDueDate {
            rows.append(.date(id: "due", title: AppStrings.localized("editor.task.due"), date: draft.dueAt) { [self] in
                draft.dueAt = $0
            })
        }
        return ListSection(
            id: "plan",
            header: AppStrings.localized("editor.task.plan"),
            footer: AppStrings.localized("editor.task.estimate.footer"),
            rows: rows
        )
    }

    /// This time tomorrow, on the hour.
    private static var defaultDueDate: Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        return calendar.dateInterval(of: .hour, for: tomorrow)?.start ?? tomorrow
    }

    // MARK: - Quantity

    var quantitySection: ListSection {
        let state = draft.taskID.map { store.taskQuantityProgressReadState(for: $0) } ?? TaskQuantityProgressReadState.none
        let isIncomplete = state == .incomplete
        var isUnitLocked = false
        if case let .available(progress) = state { isUnitLocked = progress.entryCount > 0 }

        var rows = [ListRow.toggle(
            id: "quantity.toggle",
            title: AppStrings.localized("task.quantity.editor.toggle"),
            isOn: draft.quantityGoal != nil || draft.requiresQuantityGoalRemovalConfirmation,
            isEnabled: isIncomplete == false,
            identifier: "task.editor.quantity.toggle"
        ) { [self] in setQuantityEnabled($0) }]
        if let goal = draft.quantityGoal {
            rows.append(.numberField(
                id: "quantity.target",
                title: AppStrings.localized("task.quantity.editor.target"),
                value: goal.targetAmount,
                identifier: "task.editor.quantity.target",
                onChange: { [self] in updateQuantityGoal(\.targetAmount, to: $0) },
                onEndEditing: onCommit
            ))
            let unit = AppStrings.localized("task.quantity.editor.unit")
            rows.append(isUnitLocked
                ? .text(id: "quantity.unit.locked", title: unit, value: goal.unitLabel, identifier: "task.editor.quantity.unit")
                : .textField(
                    id: "quantity.unit",
                    title: unit,
                    text: goal.unitLabel,
                    placeholder: unit,
                    identifier: "task.editor.quantity.unit",
                    configure: { $0.textAlignment = .right },
                    onChange: { [self] in updateQuantityGoal(\.unitLabel, to: $0) },
                    onEndEditing: onCommit
                ))
            if let error = TaskProgressDraftPersistencePolicy.quantityValidationError(for: goal) {
                rows.append(.message(
                    id: "quantity.error", text: error.localizedDescription, identifier: "task.editor.quantity.error"
                ))
            }
        }
        if isIncomplete {
            rows.append(.message(
                id: "quantity.sync.error",
                text: TaskProgressDraftMutationError.incompleteQuantityGraph.localizedDescription,
                identifier: "task.editor.quantity.sync.error"
            ))
        }
        return ListSection(
            id: "quantity",
            header: AppStrings.localized("task.quantity.editor.section"),
            footer: AppStrings.localized(
                isUnitLocked ? "task.quantity.editor.unitLockedFooter" : "task.quantity.editor.footer"
            ),
            rows: rows
        )
    }

    private func setQuantityEnabled(_ isEnabled: Bool) {
        if isEnabled {
            session.draft.setQuantityGoal(TaskQuantityGoalDraft(
                unitLabel: AppStrings.localized("task.quantity.editor.defaultUnit")
            ))
        } else if draft.baseline?.quantityGoalMutationID == nil {
            session.draft.setQuantityGoal(nil)
        } else {
            // The switch goes back on until the removal is confirmed.
            page.reload()
            page.confirm(
                title: AppStrings.localized("task.quantity.editor.remove.title"),
                message: AppStrings.localized("task.quantity.editor.remove.message"),
                actionTitle: AppStrings.localized("task.quantity.editor.remove.confirm"),
                actionIdentifier: "task.editor.quantity.remove.confirm"
            ) { [session] in session.draft.confirmQuantityGoalRemoval() }
        }
    }

    private func updateQuantityGoal<Value>(_ field: WritableKeyPath<TaskQuantityGoalDraft, Value>, to value: Value) {
        guard var goal = draft.quantityGoal else { return }
        goal[keyPath: field] = value
        session.draft.setQuantityGoal(goal)
    }

    // MARK: - Recurrence

    var recurrenceSection: ListSection {
        let isGenerated = draft.taskID.map(store.isGeneratedRecurrenceTask(taskID:)) ?? false
        let isBlocked = draft.baseline?.recurrenceRuleMutationID == nil
            && draft.taskID.map(store.taskHasActiveWork(taskID:)) ?? false
        var rows: [ListRow]
        if isGenerated {
            rows = [.text(
                id: "recurrence.generated",
                title: AppStrings.localized("task.recurrence.editor.generatedTask"),
                symbol: "calendar.badge.clock",
                identifier: "task.editor.recurrence.generated"
            )]
        } else {
            rows = [.toggle(
                id: "recurrence.daily",
                title: AppStrings.localized("task.recurrence.editor.daily"),
                isOn: draft.dailyRecurrence?.isEnabled == true,
                isEnabled: isBlocked == false || draft.dailyRecurrence != nil,
                identifier: "task.editor.recurrence.daily"
            ) { [session] in session.draft.setDailyRecurrenceEnabled($0) }]
            if isBlocked, draft.dailyRecurrence != nil {
                rows.append(.message(
                    id: "recurrence.error",
                    text: TaskRecurrenceMutationError.templateHasActiveWork.localizedDescription,
                    identifier: "task.editor.recurrence.activeWork.error"
                ))
            }
        }
        return ListSection(
            id: "recurrence",
            header: AppStrings.localized("task.recurrence.editor.section"),
            footer: recurrenceFooter(isGenerated: isGenerated, isBlocked: isBlocked),
            rows: rows
        )
    }

    private func recurrenceFooter(isGenerated: Bool, isBlocked: Bool) -> String {
        let key: String
        if isGenerated {
            key = "generatedFooter"
        } else if isBlocked {
            key = "activeWorkFooter"
        } else if let recurrence = draft.dailyRecurrence {
            if recurrence.isEnabled, let goal = draft.quantityGoal {
                return String.localizedStringWithFormat(
                    AppStrings.localized("task.recurrence.editor.quantityFooterFormat"),
                    Int64(goal.targetAmount), goal.unitLabel
                )
            }
            key = recurrence.isEnabled ? "footer" : "pausedFooter"
        } else {
            key = "offFooter"
        }
        return AppStrings.localized("task.recurrence.editor.\(key)")
    }

    // MARK: - Checklist

    private static let addItemRow = "checklist.add"

    var checklistSection: ListSection {
        var add = ListRow.button(
            id: Self.addItemRow,
            title: AppStrings.localized("editor.checklist.add"),
            symbol: "plus"
        ) { [self] in addChecklistItem() }
        add.isReorderable = false
        return ListSection(
            id: "checklist",
            header: AppStrings.localized("editor.checklist.title"),
            footer: AppStrings.localized("editor.checklist.footer"),
            rows: session.orderedChecklistItems.map(checklistRow) + [add],
            onReorder: { [self] rowIDs in
                session.reorderChecklistItems(rowIDs.compactMap(UUID.init(uuidString:)))
                // A drop that changes nothing still left the row elsewhere.
                page.reload()
            }
        )
    }

    private func checklistRow(_ item: ChecklistEditorDraft) -> ListRow {
        let id = item.id
        let rowID = id.uuidString
        let content = ChecklistRowView.Content(
            id: id,
            title: item.title,
            isCompleted: item.isCompleted,
            colorHex: item.colorHex,
            placeholder: AppStrings.localized("editor.checklist.itemPlaceholder"),
            identifierPrefix: "task.editor.checklist",
            onRename: { [session] title in session.updateChecklistItem(id: id) { $0.title = title } },
            onToggle: { [self] in
                // The title was just left. What changed elsewhere meanwhile comes
                // first, or this would be an edit of an outdated task.
                page.updatePropertiesIfNeeded()
                session.toggleChecklistItem(id: id)
            },
            onType: { [session] text in session.updateChecklistItem(id: id) { $0.title = text } },
            onReturn: { [self] in addChecklistItem(after: id) },
            onDeleteEmpty: { [session] in session.deleteUnsavedChecklistItem(id: id) },
            onEndEditing: { [self] in
                session.finishEditingChecklistItem(id: id)
                onCommit()
            }
        )
        var row = ListRow(id: rowID, configuration: { [weak self] _ in
            ViewConfiguration<ChecklistRowView>(
                insets: .init(top: 2, leading: 16, bottom: 2, trailing: 16),
                make: {
                    let row = ChecklistRowView()
                    row.trailing.addArrangedSubview(ChecklistSymbolButton())
                    return row
                },
                update: { row in
                    row.configure(content)
                    let button = row.trailing.arrangedSubviews.first as? ChecklistSymbolButton
                    button?.configure(item) { self?.openSymbolPicker(for: id) }
                }
            )
        }, onSelect: { [self] in page.beginEditing(row: rowID) })
        row.trailingSwipe = [RowAction(
            title: AppStrings.delete, symbol: "trash", isDestructive: true, allowsFullSwipe: false
        ) { [session] in session.deleteChecklistItem(id: id) }]
        return row
    }

    /// Return on an item without a title ends the list instead of growing it.
    private func addChecklistItem(after id: UUID? = nil) {
        if let id, session.draft.checklistItems.first(where: { $0.id == id })?.isBlank == true {
            page.view.endEditing(true)
            return
        }
        // Saves what was typed before a blank item holds saving back.
        onCommit()
        page.beginEditing(row: session.addChecklistItem(after: id).uuidString)
        // The page says what is not saved only while no field is in use.
        page.reload()
    }

    private func openSymbolPicker(for id: UUID) {
        page.view.endEditing(true)
        guard let item = session.draft.checklistItems.first(where: { $0.id == id }) else { return }
        page.show(SymbolPickerViewController(
            symbolName: item.iconName, colorHex: item.colorHex, offersNone: true
        ) { [self] symbol, color in
            session.updateChecklistItem(id: id) {
                $0.iconName = symbol
                $0.colorHex = color
            }
            onCommit()
        }, sender: nil)
    }

    // MARK: - Notes

    private static let notesRow = "notes"

    var notesSection: ListSection {
        let isNew = draft.taskID == nil
        let button = isEditingNotes
            ? RowAction(
                title: AppStrings.localized(isNew ? "task.notes.preview" : "task.notes.doneEditing"),
                swipeTitle: isNew ? nil : AppStrings.done,
                identifier: "task.editor.notes.done"
            ) { [self] in showNotesPreview() }
            : RowAction(
                title: AppStrings.localized("task.notes.edit"),
                swipeTitle: AppStrings.edit,
                identifier: "task.editor.notes.edit"
            ) { [self] in editNotes() }
        let row: ListRow = if isEditingNotes {
            .textView(
                id: Self.notesRow,
                text: draft.notes,
                minimumHeight: 88,
                identifier: "task.editor.notes.field",
                accessibilityLabel: AppStrings.localized("editor.task.notes"),
                onChange: { [self] in draft.notes = $0 },
                onEndEditing: onCommit
            )
        } else if UserText.note(draft.notes) == nil {
            .text(
                id: "notes.empty",
                title: AppStrings.localized("task.notes.empty"),
                symbol: "note.text",
                titleColor: .secondaryLabel,
                identifier: "task.editor.notes.empty"
            ) { [self] in editNotes() }
        } else {
            .markdown(id: "notes.preview", text: draft.notes, identifier: "task.detail.notes.markdown")
        }
        return ListSection(
            id: "notes",
            headerConfiguration: SectionHeaderView.configuration(
                title: AppStrings.localized("editor.task.notes"), button: button
            ),
            rows: [row]
        )
    }

    private func editNotes() {
        isEditingNotes = true
        page.beginEditing(row: Self.notesRow)
    }

    private func showNotesPreview() {
        page.view.endEditing(true)
        isEditingNotes = false
        page.reload()
    }
}

/// Shows a checklist item's symbol and opens its picker.
private final class ChecklistSymbolButton: PressableButton {
    init() {
        super.init(frame: .zero)
        configuration = .plain()
        configuration?.contentInsets = .zero
        configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 19)
        contentHorizontalAlignment = .trailing
        accessibilityLabel = AppStrings.localized("editor.task.symbolColor")
        snp.makeConstraints { $0.size.equalTo(Theme.minimumTarget) }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(_ item: ChecklistEditorDraft, action: @escaping () -> Void) {
        let visual = TaskVisualPresentation(iconName: item.iconName, colorHex: item.colorHex)
        // The default symbol is a checkmark, which would look like the circle before the title.
        let hasSymbol = visual.symbolName != ChecklistVisualSanitizer.defaultIcon
        let isDefault = ChecklistVisualSanitizer.isDefault(iconName: item.iconName, colorHex: item.colorHex)
        configuration?.image = UIImage(systemName: hasSymbol ? visual.symbolName : "square.dashed")
        configuration?.baseForegroundColor = isDefault ? .tertiaryLabel : UIColor.task(hex: visual.colorHex) ?? .tintColor
        alpha = item.isCompleted ? 0.4 : 1
        accessibilityIdentifier = "symbol.picker.open.checklist.\(item.id.uuidString)"
        onlyAction(for: .primaryActionTriggered, action)
    }
}
