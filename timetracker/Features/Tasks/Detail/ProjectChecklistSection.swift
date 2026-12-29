import SnapKit
import UIKit

/// The checklist section of a project page backed by `TaskEditorSession`.
/// Preserves inline editing, completion toggles, drag reordering, symbol/color
/// picking, IME composition, remote rebasing, and undoable item deletion.
final class ProjectChecklistSection {
    private static let addItemRow = "checklist.add"

    private let session: TaskEditorSession
    private unowned let page: ListViewController
    /// Runs when a discrete checklist edit is ready to save.
    var onCommit: () -> Void = {}
    /// Runs while typing inside a checklist item so debounced saves preserve input.
    var onTyping: () -> Void = {}

    init(session: TaskEditorSession, page: ListViewController) {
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
                session.reorderChecklistItems(rowIDs.compactMap(UUID.init(uuidString:)))
                onCommit()
                page.reload()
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
            placeholder: AppStrings.localized("editor.checklist.itemPlaceholder"),
            showsTrailingWhenIdle: ChecklistVisualSanitizer.isDefault(iconName: item.iconName, colorHex: item.colorHex) == false,
            onRename: { [session] title in session.updateChecklistItem(id: id) { $0.title = title } },
            onToggle: { [self] in
                session.toggleChecklistItem(id: id)
                onCommit()
            },
            onType: { [self] text in
                session.updateChecklistItem(id: id) { $0.title = text }
                onTyping()
            },
            onReturn: { [self] in addChecklistItem(after: id) },
            onDeleteEmpty: { [self] in
                session.deleteUnsavedChecklistItem(id: id)
                onCommit()
            },
            onEndEditing: { [self] in
                session.finishEditingChecklistItem(id: id)
                onCommit()
            }
        )
        var row = ListRow(id: rowID, configuration: { [weak self] _ in
            ViewConfiguration<ChecklistRowView>(
                insets: .init(top: 0, leading: 0, bottom: 0, trailing: 8),
                make: {
                    let row = ChecklistRowView()
                    row.trailing.addArrangedSubview(ChecklistSymbolButton())
                    return row
                },
                update: { row in
                    let button = row.trailing.arrangedSubviews.first as? ChecklistSymbolButton
                    button?.configure(item) { self?.openSymbolPicker(for: id) }
                    row.configure(content)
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

    private func deleteChecklistItem(id: UUID) {
        page.view.endEditing(true)
        guard let removed = session.deleteChecklistItem(id: id) else { return }
        onCommit()
        guard removed.item.isBlank == false else { return }
        let item = removed.item
        let index = removed.index
        UndoToast.show(
            in: page,
            message: String(format: AppStrings.localized("tasks.undo.deletedFormat"), item.title),
            actionName: AppStrings.delete
        ) { [weak self] in
            guard let self else { return false }
            session.synchronize()
            session.restoreChecklistItem(item, at: index)
            onCommit()
            return true
        }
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
        let visual = TaskVisualPresentation(iconName: item.iconName, colorHex: item.colorHex)
        // The default symbol is a checkmark, which would look like the circle before the title.
        let hasSymbol = visual.symbolName != ChecklistVisualSanitizer.defaultIcon
        let isDefault = ChecklistVisualSanitizer.isDefault(iconName: item.iconName, colorHex: item.colorHex)
        configuration?.image = UIImage(systemName: isDefault ? "paintpalette" : hasSymbol ? visual.symbolName : "circle.fill")
        configuration?.baseForegroundColor = isDefault ? .tintColor : UIColor.task(hex: visual.colorHex) ?? .tintColor
        alpha = item.isCompleted ? 0.4 : 1
        onlyAction(for: .primaryActionTriggered, action)
    }
}
