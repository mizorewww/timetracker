import Foundation

enum AppDeepLinkHandlingDisposition: Equatable {
    case handled
    case deferred
    case rejected
}

extension SceneContext {
    func handleDeepLink(_ url: URL) -> AppDeepLinkHandlingDisposition {
        let router = AppDeepLinkRouter()
        guard let action = router.action(for: url) else { return .rejected }

        if presentationRouter.canPresent == false {
            switch action {
            case .startTimer, .stopTimer:
                break
            case .open, .openSettings, .startTimerPicker, .newTask, .newInboxItem, .openTask:
                return .deferred
            }
        }

        switch action {
        case let .open(destination):
            store.showDestination(destination)
            return .handled
        case .openSettings:
            return presentationRouter.present(.settings(nil)) ? .handled : .deferred
        case .startTimerPicker:
            guard presentationRouter.present(.startTaskPicker) else { return .deferred }
            store.showDestination(.today)
            return .handled
        case let .startTimer(taskID):
            start(taskID: taskID) { store.showDestination(.today) }
            return .handled
        case let .stopTimer(taskID):
            let segments = taskID.map { [store.activeSegment(for: $0)].compactMap(\.self) } ?? store.activeSegments
            store.showDestination(.today)
            if segments.count == 1 {
                stop(segments[0])
            } else if segments.isEmpty {
                undoManager?.showToast(AppStrings.localized("timer.toast.noneToStop"))
            } else if presentationRouter.present(.startTaskPicker) == false {
                // Another sheet is open.
                undoManager?.showToast(AppStrings.localized("timer.toast.severalToStop"))
            }
            return .handled
        case .newTask:
            guard presentationRouter.presentNewTask(
                using: store,
                preservingDestination: .tasks
            ) else {
                return .deferred
            }
            store.showDestination(.tasks)
            return .handled
        case .newInboxItem:
            return presentationRouter.present(.inboxCapture()) ? .handled : .deferred
        case let .openTask(taskID):
            guard store.isTaskDetailRouteValid(taskID) else {
                return .rejected
            }
            store.openTaskDetail(taskID)
            return .handled
        }
    }
}
