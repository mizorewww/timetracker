import SwiftUI

extension TaskHierarchyPicker {
    func emptyState(_ projection: TaskHierarchyProjection) -> some View {
        ContentUnavailableView {
            Label(
                emptyStateTitle(projection),
                systemImage: projection.hasVisibleTasks
                    ? "magnifyingglass"
                    : "checklist"
            )
        } description: {
            Text(emptyStateDescription(projection))
        } actions: {
            if projection.isSearching {
                Button(AppStrings.localized("tasks.search.clear")) {
                    searchText = ""
                }
                .buttonStyle(.borderedProminent)
            }

            if case .timer = mode, let onCreateTask {
                createTaskButton(
                    action: onCreateTask,
                    isSecondary: projection.isSearching
                )
            }
        }
    }

    @ViewBuilder
    private func createTaskButton(
        action: @escaping () -> Void,
        isSecondary: Bool
    ) -> some View {
        if isSecondary {
            Button(action: action) {
                Label(AppStrings.newTask, systemImage: "plus")
            }
            .buttonStyle(.bordered)
        } else {
            Button(action: action) {
                Label(AppStrings.newTask, systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    var navigationTitle: String {
        switch mode {
        case .timer:
            store.timerPickerMode.title
        case let .singleSelection(_, context):
            context.navigationTitle
        case let .multipleSelection(_, context, _):
            context.navigationTitle
        }
    }

    var accessibilityIdentifier: String {
        switch mode {
        case .timer:
            "timer.taskPicker"
        case let .singleSelection(_, context):
            context.accessibilityIdentifier
        case let .multipleSelection(_, context, _):
            context.accessibilityIdentifier
        }
    }

    func emptyStateTitle(
        _ projection: TaskHierarchyProjection
    ) -> String {
        if projection.hasVisibleTasks {
            return AppStrings.localized("tasks.empty.search")
        }
        switch mode {
        case .timer:
            return AppStrings.localized("tasks.empty.title")
        case let .singleSelection(_, context):
            return context.emptyStateTitle
        case let .multipleSelection(_, context, _):
            return context.emptyStateTitle
        }
    }

    func emptyStateDescription(
        _ projection: TaskHierarchyProjection
    ) -> String {
        if projection.hasVisibleTasks {
            return AppStrings.localized("tasks.search.empty.description")
        }
        switch mode {
        case .timer:
            return AppStrings.localized("tasks.empty.description")
        case let .singleSelection(_, context):
            return context.emptyStateDescription
        case let .multipleSelection(_, context, _):
            return context.emptyStateDescription
        }
    }

    var disclosureTargetSize: CGFloat {
        #if os(iOS)
        44
        #else
        24
        #endif
    }
}
