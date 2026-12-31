import SnapKit
import UIKit

/// Opened from the end of the task list.
final class ArchivedTasksViewController: ListViewController {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.localized("tasks.archived.title")
        navigationItem.largeTitleDisplayMode = .never
    }

    override func makeSections() -> [ListSection] {
        let tasks = store.archivedTasks
        return [ListSection(
            id: "archivedTasks",
            footer: AppStrings.localized("tasks.archived.footer"),
            rows: tasks.isEmpty ? [emptyRow] : tasks.map(row(for:))
        )]
    }

    private var emptyRow: ListRow {
        ListRow.text(
            id: "empty",
            title: AppStrings.localized("tasks.archived.empty.title"),
            subtitle: AppStrings.localized("tasks.archived.empty.description")
        )
        .icon("archivebox", .systemOrange)
    }

    private func row(for task: TaskNode) -> ListRow {
        let taskID = task.id
        let identity = store.taskIdentityPresentation(for: task)
        let canUnarchive = store.hasArchivedAncestor(for: task) == false
        let parentFirst = AppStrings.localized("tasks.archived.parentFirst")
        let subtitle = [identity.parentPath, canUnarchive ? nil : parentFirst].compactMap(\.self)
        return ListRow.control(
            id: taskID.uuidString,
            title: identity.title,
            subtitle: subtitle.isEmpty ? nil : subtitle.joined(separator: "\n"),
            make: { () -> UIButton in
                let button = UIButton(configuration: .bordered())
                button.snp.makeConstraints { $0.height.greaterThanOrEqualTo(Theme.minimumTarget) }
                return button
            },
            update: { [weak self] button in
                button.configuration?.title = AppStrings.localized("task.action.unarchive")
                button.isEnabled = canUnarchive
                button.accessibilityHint = canUnarchive
                    ? AppStrings.localized("tasks.archived.unarchive.hint")
                    : parentFirst
                button.onlyAction(for: .primaryActionTriggered) {
                    guard let self else { return }
                    let archivedAt = task.archivedAt
                    guard self.context.feedbackRouter.perform(title: AppStrings.localized("task.action.unarchive"), {
                        try self.store.unarchiveTasks(taskIDs: [taskID])
                    }) != nil else { return }
                    self.context.registerUndo(
                        name: String(format: AppStrings.localized("undo.task.unarchiveFormat"), identity.title),
                        message: String(format: AppStrings.localized("tasks.undo.unarchivedFormat"), identity.title)
                    ) {
                        try $0.archiveTasks(taskIDs: [taskID], archivedAt: archivedAt)
                        return true
                    }
                }
            }
        )
        .icon(identity.visual)
    }
}
