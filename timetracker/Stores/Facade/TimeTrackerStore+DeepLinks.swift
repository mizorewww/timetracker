import Foundation

enum AppDeepLinkHandlingDisposition: Equatable {
    case handled
    case deferred
    case rejected
}

extension TimeTrackerStore {
    func handleDeepLink(
        _ url: URL,
        presentationRouter: AppPresentationRouter
    ) -> AppDeepLinkHandlingDisposition {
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
            showDestination(destination)
            return .handled
        case .openSettings:
            return presentationRouter.present(.settings(nil)) ? .handled : .deferred
        case .startTimerPicker:
            guard presentationRouter.present(.startTaskPicker) else { return .deferred }
            showDestination(.today)
            return .handled
        case let .startTimer(taskID):
            let feedback = presentationRouter.feedbackRouter
            guard feedback.perform({
                try startTask(taskID: taskID, movesToToday: true)
            }) == true else {
                return .rejected
            }
            showDestination(.today)
            return .handled
        case let .stopTimer(taskID):
            let didStop = presentationRouter.feedbackRouter.perform {
                if let taskID { try stopTimer(taskID: taskID) } else { try stopTimer() }
            }
            guard didStop == true else {
                return .rejected
            }
            showDestination(.today)
            return .handled
        case .newTask:
            guard presentationRouter.presentNewTask(
                using: self,
                preservingDestination: .tasks
            ) else {
                return .deferred
            }
            showDestination(.tasks)
            return .handled
        case .newInboxItem:
            return presentationRouter.present(.inboxCapture) ? .handled : .deferred
        case let .openTask(taskID):
            guard isTaskDetailRouteValid(taskID) else {
                return .rejected
            }
            openTaskDetail(taskID)
            return .handled
        }
    }
}
