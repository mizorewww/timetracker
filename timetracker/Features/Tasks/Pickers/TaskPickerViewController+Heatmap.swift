import UIKit

extension TaskPickerViewController {
    /// Chooses the tasks of the Today heatmap. Push it; every tap is saved.
    static func todayHeatmap(context: SceneContext) -> TaskPickerViewController {
        let store = context.store
        let maximum = AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount
        let save = { (taskIDs: [UUID]) in
            _ = context.feedbackRouter.perform(title: AppStrings.localized("heatmap.settings.title")) {
                try store.setTodayHeatmapTaskIDs(taskIDs)
            }
        }
        let picker = TaskPickerViewController(
            context: context,
            mode: .multipleSelection(
                selectedTaskIDs: Set(store.todayHeatmapSelectedTaskIDs),
                context: .todayHeatmap,
                maximumSelectionCount: maximum
            ),
            showsCancel: false,
            onSelect: { taskID in
                let selected = store.todayHeatmapSelectedTaskIDs
                if selected.contains(taskID) {
                    save(selected.filter { $0 != taskID })
                } else if selected.count < maximum {
                    save(selected + [taskID])
                }
            }
        )
        picker.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            menu: UIMenu(children: [UIDeferredMenuElement.uncached { completion in
                completion(clearingActions(store: store, save: save))
            }])
        )
        picker.navigationItem.rightBarButtonItem?.accessibilityLabel = AppStrings.localized("common.more")
        picker.navigationItem.rightBarButtonItem?.accessibilityIdentifier = "settings.todayHeatmap.taskPicker.more"
        return picker
    }

    /// Archived tasks stay selected without a row, so they have their own action.
    private static func clearingActions(
        store: TimeTrackerStore,
        save: @escaping ([UUID]) -> Void
    ) -> [UIAction] {
        let selected = store.todayHeatmapSelectedTaskIDs
        let selectable = store.todayHeatmapSelectableTaskIDs
        let shown = selected.filter { taskID in
            selectable.contains(taskID) && store.task(for: taskID).map(store.isTaskVisible) == true
        }
        var actions = [UIAction(
            title: AppStrings.localized("heatmap.picker.clear"),
            image: UIImage(systemName: "xmark.circle"),
            attributes: selected.isEmpty ? .disabled : []
        ) { _ in save([]) }]
        if shown.count < selected.count {
            actions.append(UIAction(
                title: AppStrings.localized("heatmap.picker.removeHidden"),
                subtitle: String.localizedStringWithFormat(
                    AppStrings.localized("heatmap.picker.hiddenSelectionCount"),
                    selected.count - shown.count
                ),
                image: UIImage(systemName: "eye.slash")
            ) { _ in save(shown) })
        }
        return actions
    }
}
