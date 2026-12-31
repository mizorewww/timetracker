import SnapKit
import UIKit

/// The checklist section of a project page backed by `TaskEditorSession`.
/// Preserves inline editing, completion toggles, drag reordering, symbol/color
/// picking, IME composition, remote rebasing, and undoable checklist edits.
final class ProjectChecklistSection {
    private static let addItemRow = "checklist.add"

    private let context: SceneContext
    private let session: TaskEditorSession
    private unowned let page: ListViewController
    /// The item being typed in and the title it had before, nil for a new one. What is
    /// saved while typing becomes one undo step of this item alone when editing ends.
    private var editedItem: (id: UUID, titleBefore: String?)?
    /// Runs when a discrete checklist edit is ready to save.
    var onCommit: () -> Void = {}
    /// Runs while typing inside a checklist item so debounced saves preserve input.
    var onTyping: () -> Void = {}

    init(context: SceneContext, session: TaskEditorSession, page: ListViewController) {
        self.context = context
        self.session = session
        self.page = page
    }

    var section: ListSection {
        var add = ListRow.button(
            id: Self.addItemRow,
            title: AppStrings.localized("editor.checklist.add"),
            symbol: "plus"
        ) { [self] in addChecklistItem() }
        add.isReorderable = false
        return ListSection(
            id: "checklist",
            header: AppStrings.localized("editor.checklist.title"),
            rows: session.orderedChecklistItems.map(checklistRow) + [add],
            onReorder: { [self] rowIDs in
                let before = session.stored
                session.reorderChecklistItems(rowIDs.compactMap(UUID.init(uuidString:)))
                let name = String(format: AppStrings.localized("undo.checklist.reorderedFormat"), before.title)
                save(from: before, name: name, toastMessage: page.movedMessage(in: rowIDs) { rowID in
                    session.draft.checklistItems.first { $0.id.uuidString == rowID }?.title
                })
            }
        )
    }

    /// Return on an item without a title ends the list instead of growing it.
    func addChecklistItem(after id: UUID? = nil) {
        if let id, session.draft.checklistItems.first(where: { $0.id == id })?.isBlank == true {
            page.view.endEditing(true)
            return
        }
        page.beginEditing(row: session.addChecklistItem(after: id).uuidString)
        page.reload()
    }

    private func checklistRow(_ item: ChecklistEditorDraft) -> ListRow {
        let id = item.id
        let rowID = id.uuidString
        let content = ChecklistRowView.Content(
            id: id,
            title: item.title,
            isCompleted: item.isCompleted,
            colorHex: item.colorHex,
            isSquare: true,
            placeholder: AppStrings.localized("editor.checklist.itemPlaceholder"),
            showsTrailingWhenIdle: ChecklistVisualSanitizer.isDefault(iconName: item.iconName, colorHex: item.colorHex) == false,
            onRename: { [self] title in
                rememberTitle(of: id)
                session.updateChecklistItem(id: id) { $0.title = title }
            },
            onToggle: { [self] in
                context.undoManager?.endTyping()
                // What is still being composed is no part of this step.
                page.saveTyping()
                let before = session.stored
                session.toggleChecklistItem(id: id)
                let updated = session.draft.checklistItems.first { $0.id == id }
                let title = updated?.title ?? item.title
                let isCompleted = updated?.isCompleted ?? !item.isCompleted
                func text(_ completed: String, _ reopened: String) -> String {
                    String(format: AppStrings.localized(isCompleted ? completed : reopened), title)
                }
                save(
                    from: before, name: text("undo.task.completeFormat", "undo.task.reopenFormat"),
                    toastMessage: text("tasks.undo.completedFormat", "tasks.undo.reopenedFormat")
                )
            },
            onType: { [self] text in
                rememberTitle(of: id)
                // A title that was deleted altogether is again what it was, also where a part of it was saved.
                let title = UserText.singleLine(text).isEmpty ? editedItem?.titleBefore ?? "" : text
                session.updateChecklistItem(id: id) { $0.title = title }
                onTyping()
            },
            onReturn: { [self] in addChecklistItem(after: id) },
            onDeleteEmpty: { [self] in
                session.deleteUnsavedChecklistItem(id: id)
                onCommit()
            },
            onEndEditing: { [self] in finishTextEditing(for: id) }
        )
        var row = ListRow(id: rowID, configuration: { [weak self] state in
            ViewConfiguration<ChecklistRowView>(
                insets: .init(top: 0, leading: 0, bottom: 0, trailing: 8),
                leadingOutset: CompletionButton.leadingInset,
                make: {
                    let row = ChecklistRowView()
                    row.trailing.addArrangedSubview(ChecklistSymbolButton())
                    return row
                },
                update: { row in
                    let button = row.trailing.arrangedSubviews.first as? ChecklistSymbolButton
                    button?.configure(item) { self?.openSymbolPicker(for: id) }
                    row.configure(content, isSelecting: state.isEditing)
                }
            )
        })
        row.trailingSwipe = [RowAction(
            title: AppStrings.delete, symbol: "trash", isDestructive: true, allowsFullSwipe: false
        ) { [weak self] in
            self?.deleteChecklistItem(id: id)
        }]
        row.menu = [RowAction(
            title: AppStrings.localized("editor.task.symbolColor"), symbol: "paintpalette"
        ) { [weak self] in
            self?.openSymbolPicker(for: id)
        }]
        return row
    }

    private func rememberTitle(of id: UUID) {
        guard editedItem?.id != id else { return }
        editedItem = (id, session.stored.checklistItems.first { $0.id == id }?.title)
    }

    private func finishTextEditing(for id: UUID) {
        guard let edited = editedItem, edited.id == id else {
            session.finishEditingChecklistItem(id: id)
            onCommit()
            return
        }
        editedItem = nil
        // Part of a new title that was cleared again may have been saved while typing.
        if session.draft.checklistItems.first(where: { $0.id == id })?.isBlank == true {
            session.deleteChecklistItem(id: id)
        }
        onCommit()
        let saved = session.stored
        guard let index = saved.checklistItems.firstIndex(where: { $0.id == id }) else { return }
        var before = saved
        if let title = edited.titleBefore {
            before.checklistItems[index].title = title
        } else {
            before.checklistItems.remove(at: index)
        }
        let key = edited.titleBefore == nil ? "undo.checklist.addedFormat" : "undo.checklist.renamedFormat"
        let name = String(format: AppStrings.localized(key), saved.checklistItems[index].title)
        context.recordTaskSaveUndo(from: before, to: saved, name: name)
    }

    private func deleteChecklistItem(id: UUID) {
        page.view.endEditing(true)
        let before = session.stored
        guard let removed = session.deleteChecklistItem(id: id) else { return }
        guard removed.item.isBlank == false else {
            onCommit()
            return
        }
        let message = String(format: AppStrings.localized("tasks.undo.deletedFormat"), removed.item.title)
        let actionName = String(format: AppStrings.localized("undo.task.deleteFormat"), removed.item.title)
        save(from: before, name: actionName, toastMessage: message)
    }

    /// Saves the draft as one step to undo. An edit that cannot be saved is dropped.
    private func save(
        from before: TaskEditorDraft, name: String, toastMessage: String? = nil
    ) {
        if context.saveTask(session.draft, from: before, name: name, toastMessage: toastMessage) {
            session.synchronize()
        } else {
            session.draft = before
        }
        page.reload()
    }

    private func openSymbolPicker(for id: UUID) {
        page.view.endEditing(true)
        guard let item = session.draft.checklistItems.first(where: { $0.id == id }) else { return }
        page.show(SymbolPickerViewController(
            symbolName: item.iconName, colorHex: item.colorHex, offersNone: true
        ) { [self] symbol, color in
            let before = session.stored
            session.updateChecklistItem(id: id) {
                $0.iconName = symbol
                $0.colorHex = color
            }
            let title = session.draft.checklistItems.first(where: { $0.id == id })?.title ?? item.title
            let name = String(format: AppStrings.localized("undo.task.symbolFormat"), title)
            save(from: before, name: name)
        }, sender: nil)
    }
}

/// Shows the symbol or color of a checklist item and opens its picker.
private final class ChecklistSymbolButton: PressableButton {
    init() {
        super.init(frame: .zero)
        configuration = .bare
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
        let symbolName = ChecklistVisualSanitizer.sanitizedIcon(item.iconName)
        // The default symbol is a checkmark, which would look like the circle before the title.
        let hasSymbol = symbolName != ChecklistVisualSanitizer.defaultIcon
        let isDefault = ChecklistVisualSanitizer.isDefault(iconName: item.iconName, colorHex: item.colorHex)
        configuration?.image = UIImage(systemName: isDefault ? "paintpalette" : hasSymbol ? symbolName : "circle.fill")
        configuration?.baseForegroundColor = isDefault ? .tintColor : UIColor.task(hex: ChecklistVisualSanitizer.sanitizedColor(item.colorHex)) ?? .tintColor
        alpha = item.isCompleted ? 0.4 : 1
        onlyAction(for: .primaryActionTriggered, action)
    }
}
