import SwiftUI

enum TaskMenuSurface {
    case contextual
    case pullDown
}

struct TaskMenuContent: View {
    let store: TimeTrackerStore
    let task: TaskNode
    @Environment(AppPresentationRouter.self) private var presentationRouter
    var preservingDestination: TimeTrackerStore.DesktopDestination?
    var surface: TaskMenuSurface = .contextual

    private var eligibility: TaskRowActionEligibility {
        TaskRowActionEligibility(store: store, task: task)
    }

    private var showsPrimaryActions: Bool {
        eligibility.activeSegment != nil ||
            eligibility.isAvailableForTracking ||
            eligibility.isEligibleAsParent
    }

    private var showsArchiveAction: Bool {
        guard store.isTaskVisible(task) else { return false }
        if eligibility.hasActiveTimerInSubtree {
            return surface == .pullDown
        }
        return true
    }

    var body: some View {
        if let activeSegment = eligibility.activeSegment {
            Button {
                presentationRouter.feedbackRouter.perform { try store.stop(segment: activeSegment) }
            } label: {
                Label(AppStrings.localized("timer.action.stop"), systemImage: "stop.fill")
            }
        } else if eligibility.isAvailableForTracking {
            Button {
                presentationRouter.feedbackRouter.perform { try store.startTask(task) }
            } label: {
                Label(AppStrings.localized("task.action.startTimer"), systemImage: "play.fill")
            }
        }

        if eligibility.isEligibleAsParent {
            Button {
                presentationRouter.presentNewTask(
                    using: store,
                    parentID: task.id,
                    preservingDestination: preservingDestination
                )
            } label: {
                Label(AppStrings.localized("task.action.newSubtask"), systemImage: "plus")
            }
        }

        if eligibility.isAvailableForTracking {
            Button {
                presentationRouter.presentManualTime(taskID: task.id, using: store)
            } label: {
                Label(AppStrings.localized("task.action.addManualTime"), systemImage: "calendar.badge.plus")
            }
        }

        if showsPrimaryActions, showsArchiveAction {
            Divider()
        }

        if showsArchiveAction {
            archiveButton
                .disabled(eligibility.hasActiveTimerInSubtree)
        }
    }

    private var archiveButton: some View {
        Button {
            presentationRouter.archiveTask(task.id, using: store)
        } label: {
            Label(AppStrings.localized("task.action.archive"), systemImage: "archivebox")
        }
        .accessibilityIdentifier("task.action.archive.\(task.id.uuidString)")
    }
}
