import UIKit

/// Chooses and orders the tasks pinned to Quick Start.
final class QuickStartEditorViewController: EditorViewController {
    private let context: SceneContext
    private let initialIDs: [UUID]
    private var selectedIDs: [UUID]

    init(context: SceneContext, selectedIDs: [UUID]) {
        self.context = context
        initialIDs = selectedIDs
        self.selectedIDs = selectedIDs
        super.init()
        title = AppStrings.localized("quickStart.edit")
    }

    override var hasUnsavedChanges: Bool {
        selectedIDs != initialIDs
    }

    override var canSave: Bool {
        hasUnsavedChanges
    }

    /// Pinned tasks that can still be tracked.
    private var pinnedTasks: [TaskNode] {
        selectedIDs.compactMap(context.store.task(for:)).filter(context.store.isTaskAvailableForTracking)
    }

    override func save() {
        let store = context.store
        let previousIDs = initialIDs
        // A task this device has not received yet stays pinned.
        let taskIDs = selectedIDs.filter { store.task(for: $0).map(store.isTaskAvailableForTracking) ?? true }
        guard taskIDs != previousIDs else {
            dismiss(animated: true)
            return
        }
        let saved: Void? = context.feedbackRouter.perform { try store.setQuickStartTaskIDs(taskIDs) }
        guard saved != nil else { return }
        context.registerUndo(name: AppStrings.localized("quickStart.edit")) {
            try $0.setQuickStartTaskIDs(previousIDs)
            return true
        }
        dismiss(animated: true)
    }

    override func makeSections() -> [ListSection] {
        let pinned = pinnedTasks
        let available = context.store.suggestedTasks.filter { selectedIDs.contains($0.id) == false }
        var pinnedSection = ListSection(
            id: "pinned",
            header: String(format: AppStrings.localized("quickStart.pinnedHeader"), pinned.count),
            footer: AppStrings.localized("quickStart.pinnedFooter"),
            rows: pinned.enumerated().map { pinnedRow($0.element, order: $0.offset + 1) }
        )
        if pinned.isEmpty {
            pinnedSection.rows = [note("quickStart.auto", symbol: "clock.arrow.circlepath")]
        } else {
            pinnedSection.onReorder = { [weak self] rowIDs in self?.reorder(rowIDs) }
        }
        let availableSection = ListSection(
            id: "available",
            header: AppStrings.localized("quickStart.availableTasks"),
            rows: available.isEmpty
                ? [pinned.isEmpty
                    ? note("tasks.empty.title", symbol: "checklist")
                    : note("quickStart.allPinned", symbol: "checkmark.circle")]
                : available.map(availableRow)
        )
        guard selectedIDs.isEmpty == false else { return [pinnedSection, availableSection] }
        let clearSection = ListSection(id: "clear", rows: [
            .button(
                id: "clear",
                title: AppStrings.localized("quickStart.clearPinned"),
                isDestructive: true
            ) { [weak self] in
                self?.select([])
            }
            .icon("xmark.circle", .systemRed),
        ])
        return [pinnedSection, clearSection, availableSection]
    }

    private func note(_ titleKey: String, symbol: String) -> ListRow {
        .text(
            id: titleKey,
            title: AppStrings.localized(titleKey),
            titleColor: .secondaryLabel
        )
        .icon(symbol, .tintColor)
    }

    private func pinnedRow(_ task: TaskNode, order: Int) -> ListRow {
        let taskID = task.id
        let unpin = { [weak self] in
            guard let self else { return }
            select(selectedIDs.filter { $0 != taskID })
        }
        var row = taskRow(task, action: unpin)
        row.content = [row.content, order] as [AnyHashable?]
        row.accessibilityHint = AppStrings.localized("quickStart.selection.unpinHint")
        row.accessories = [
            .delete(displayed: .always, actionHandler: unpin),
            .label(text: "#\(order)"),
            .reorder(displayed: .always),
        ]
        return row
    }

    private func availableRow(_ task: TaskNode) -> ListRow {
        let taskID = task.id
        let pin = { [weak self] in
            guard let self else { return }
            select(selectedIDs + [taskID])
        }
        var row = taskRow(task, action: pin)
        row.accessibilityHint = AppStrings.localized("quickStart.selection.pinHint")
        row.accessories = [.insert(displayed: .always, actionHandler: pin)]
        return row
    }

    private func taskRow(_ task: TaskNode, action: @escaping () -> Void) -> ListRow {
        let identity = context.store.taskIdentityPresentation(for: task)
        return ListRow.text(
            id: task.id.uuidString,
            title: identity.title,
            subtitle: identity.parentPath,
            onSelect: action
        )
        .icon(identity.visual)
    }

    private func reorder(_ rowIDs: [String]) {
        let order = rowIDs.compactMap(UUID.init(uuidString:))
        select(order + selectedIDs.filter { order.contains($0) == false })
    }

    private func select(_ taskIDs: [UUID]) {
        selectedIDs = taskIDs
        reload()
    }
}
