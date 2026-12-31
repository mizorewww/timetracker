import SnapKit
import UIKit

/// Shared navigation Done button and toolbar items for multi-selecting
/// tasks in both the Projects list and a project page. The actions are words, as
/// in Mail, so that Archive and Delete cannot be mixed up.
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
            title: AppStrings.localized("task.action.complete")
        ) { [weak self] _ in self?.completeSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.complete"
        return item
    }()

    private lazy var moveItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.localized("tasks.action.move")
        ) { [weak self] _ in self?.moveSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.move"
        return item
    }()

    private lazy var archiveItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.localized("task.action.archive")
        ) { [weak self] _ in self?.archiveSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.archive"
        return item
    }()

    private lazy var deleteItem: UIBarButtonItem = {
        let item = UIBarButtonItem(primaryAction: UIAction(
            title: AppStrings.delete
        ) { [weak self] _ in self?.deleteSelected() })
        item.accessibilityIdentifier = "tasks.multiselect.delete"
        return item
    }()

    /// Why Archive and Delete are dimmed, right above them.
    private lazy var reasonBar: UIView = {
        let bar = UIView(), reason = ToastView(message: AppStrings.localized("tasks.selection.stopFirst"))
        bar.addSubview(reason)
        reason.snp.makeConstraints { make in
            make.verticalEdges.centerX.equalToSuperview()
            make.width.lessThanOrEqualToSuperview().offset(-32)
        }
        bar.isUserInteractionEnabled = false
        return bar
    }()

    private(set) lazy var items: [UIBarButtonItem] = [
        completeItem,
        .flexibleSpace(),
        moveItem,
        .flexibleSpace(),
        archiveItem,
        .flexibleSpace(),
        deleteItem,
    ]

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
        presenter.bottomBar = hasActiveTimer ? reasonBar : nil
        completeItem.isEnabled = hasSelection && hasIncomplete
        moveItem.isEnabled = hasSelection
        archiveItem.isEnabled = hasSelection && hasActiveTimer == false
        deleteItem.isEnabled = hasSelection && hasActiveTimer == false
        deleteItem.tintColor = deleteItem.isEnabled ? .systemRed : nil
    }

    private func completeSelected() {
        let tasks = selectedTasks()
        guard tasks.isEmpty == false else { return }
        TaskActions.toggleCompleted(tasks, in: context) { [weak self] in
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
        TaskActions.archive(tasks, in: context) { [weak self] in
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
