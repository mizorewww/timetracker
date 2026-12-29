import UIKit

/// Shared navigation Done button and system bottom toolbar for multi-selecting
/// tasks in both the Projects list and a project page.
@MainActor
final class TaskMultiSelectToolbar {
    private let context: SceneContext
    private unowned let presenter: ListViewController
    private let selectedTasks: () -> [TaskNode]
    private let onExit: () -> Void

    private(set) lazy var doneItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            systemItem: .done,
            primaryAction: UIAction { [weak self] _ in self?.onExit() }
        )
        item.accessibilityIdentifier = "tasks.multiselect.done"
        return item
    }()

    private lazy var completeItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.localized("task.action.complete"),
            image: UIImage(systemName: "checkmark.circle")
        ) { [weak self] _ in self?.completeSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.complete"
        return item
    }()

    private lazy var moveItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.localized("tasks.action.move"),
            image: UIImage(systemName: "folder")
        ) { [weak self] _ in self?.moveSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.move"
        return item
    }()

    private lazy var archiveItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.localized("task.action.archive"),
            image: UIImage(systemName: "archivebox")
        ) { [weak self] _ in self?.archiveSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.archive"
        return item
    }()

    private lazy var deleteItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.delete,
            image: UIImage(systemName: "trash")
        ) { [weak self] _ in self?.deleteSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.delete"
        return item
    }()

    private(set) lazy var bar: UIToolbar = {
        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.items = [
            completeItem,
            .flexibleSpace(),
            moveItem,
            .flexibleSpace(),
            archiveItem,
            .flexibleSpace(),
            deleteItem,
        ]
        toolbar.sizeToFit()
        toolbar.accessibilityIdentifier = "tasks.multiselect.toolbar"
        return toolbar
    }()

    init(
        context: SceneContext,
        presenter: ListViewController,
        selectedTasks: @escaping () -> [TaskNode],
        onExit: @escaping () -> Void
    ) {
        self.context = context
        self.presenter = presenter
        self.selectedTasks = selectedTasks
        self.onExit = onExit
    }

    func update() {
        let tasks = selectedTasks()
        presenter.title = String.localizedStringWithFormat(
            AppStrings.localized("tasks.selection.countFormat"),
            tasks.count
        )
        let hasSelection = tasks.isEmpty == false
        let hasIncomplete = tasks.contains {
            context.store.rowActionTarget(for: $0).actionTask.isCompleted == false
        }
        let hasActiveTimer = tasks.contains {
            context.store.hasActiveTimer(inTaskSubtree: $0.id)
        }
        completeItem.isEnabled = hasSelection && hasIncomplete
        moveItem.isEnabled = hasSelection
        archiveItem.isEnabled = hasSelection && hasActiveTimer == false
        deleteItem.isEnabled = hasSelection && hasActiveTimer == false
        deleteItem.tintColor = deleteItem.isEnabled ? .systemRed : nil
    }

    private func completeSelected() {
        let tasks = selectedTasks()
        guard tasks.isEmpty == false else { return }
        TaskActions.toggleCompleted(tasks, in: context, presenter: presenter) { [weak self] in
            self?.onExit()
        }
    }

    private func moveSelected() {
        let tasks = selectedTasks()
        guard tasks.isEmpty == false else { return }
        TaskActions.presentMove(for: tasks, in: context, presenter: presenter) { [weak self] in
            self?.onExit()
        }
    }

    private func archiveSelected() {
        let tasks = selectedTasks()
        guard tasks.isEmpty == false else { return }
        TaskActions.archive(tasks, in: context, presenter: presenter) { [weak self] in
            self?.onExit()
        }
    }

    private func deleteSelected() {
        let tasks = selectedTasks()
        guard tasks.isEmpty == false else { return }
        TaskActions.confirmDelete(tasks, in: context, presenter: presenter) { [weak self] in
            self?.onExit()
        }
    }
}
