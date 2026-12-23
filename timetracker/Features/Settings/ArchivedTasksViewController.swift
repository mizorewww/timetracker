import UIKit

final class ArchivedTasksViewController: SettingsPageViewController {
    override func makeSections() -> [ListSection] {
        let tasks = store.archivedTasks
        return [ListSection(
            id: "archivedTasks",
            header: AppStrings.localized("settings.archivedTasks.title"),
            footer: AppStrings.localized("settings.archivedTasks.footer"),
            rows: tasks.isEmpty ? [emptyRow] : tasks.map(row(for:))
        )]
    }

    private var emptyRow: ListRow {
        ListRow.text(
            id: "empty",
            title: AppStrings.localized("settings.archivedTasks.empty.title"),
            subtitle: AppStrings.localized("settings.archivedTasks.empty.description"),
            identifier: "settings.archivedTasks.empty"
        )
        .icon("archivebox", .systemGray)
    }

    private func row(for task: TaskNode) -> ListRow {
        let taskID = task.id
        let identity = store.taskIdentityPresentation(for: task)
        let canUnarchive = store.hasArchivedAncestor(for: task) == false
        let parentFirst = AppStrings.localized("settings.archivedTasks.parentFirst")
        let subtitle = [identity.parentPath, canUnarchive ? nil : parentFirst].compactMap(\.self)
        return ListRow.control(
            id: taskID.uuidString,
            title: identity.title,
            subtitle: subtitle.isEmpty ? nil : subtitle.joined(separator: "\n"),
            make: { UIButton(configuration: .bordered()) },
            update: { [weak self] button in
                button.configuration?.title = AppStrings.localized("task.action.unarchive")
                button.isEnabled = canUnarchive
                button.accessibilityIdentifier = "settings.archivedTasks.unarchive.\(taskID.uuidString)"
                button.accessibilityHint = canUnarchive
                    ? AppStrings.localized("settings.archivedTasks.unarchive.hint")
                    : parentFirst
                button.onlyAction(for: .primaryActionTriggered) {
                    guard let self else { return }
                    self.perform(AppStrings.localized("task.action.unarchive")) {
                        try self.store.unarchiveTask(taskID: taskID)
                    }
                }
            }
        )
        .icon(identity.visual)
    }
}
