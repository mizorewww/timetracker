import SwiftData
import UIKit

/// What every screen of a scene is built from.
struct SceneContext {
    let store: TimeTrackerStore
    let presentationRouter: AppPresentationRouter
    let feedbackRouter: AppSceneFeedbackRouter
}

/// Owns one scene: its store, its root controller and everything that runs
/// with the scene's lifecycle.
final class SceneCoordinator {
    let context: SceneContext
    let rootViewController: RootViewController
    private let presenter: ScenePresenter
    private let recurrenceScheduler: TaskRecurrenceScheduler
    private let pendingDeepLink = PendingDeepLink()
    private var sheetTask: Task<Void, Never>?

    init() {
        let feedbackRouter = AppSceneFeedbackRouter()
        context = SceneContext(
            store: TimeTrackerStore(),
            presentationRouter: AppPresentationRouter(feedbackRouter: feedbackRouter),
            feedbackRouter: feedbackRouter
        )
        rootViewController = RootViewController(context: context)
        presenter = ScenePresenter(context: context, host: rootViewController, showsFeedback: true)
        recurrenceScheduler = TaskRecurrenceScheduler(store: context.store)
        // Quitting on the Mac need not deactivate the scene first.
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveBeforeTermination), name: UIApplication.willTerminateNotification, object: nil
        )
    }

    @objc private func saveBeforeTermination() {
        // Every field saves when it ends, in a sheet as well.
        rootViewController.viewIfLoaded?.window?.endEditing(true)
        context.presentationRouter.saveOpenTaskDetail()
    }

    func start() {
        presenter.start()
        context.feedbackRouter.perform {
            try context.store.configureIfNeeded(context: AppModelContainerFactory.shared.mainContext)
        }
        rootViewController.showContent()
        guard AppCloudSync.allowsUserWrites else { return }
        let router = context.presentationRouter
        sheetTask = Task { [weak self] in
            // A link that must wait for an open sheet runs when it closes.
            for await sheetID in Observations({ router.sheet?.id }) where sheetID == nil {
                self?.drainPendingDeepLink()
            }
        }
        context.store.materializeCurrentDailyTaskRecurrences()
    }

    func stop() {
        sheetTask?.cancel()
        presenter.stop()
        recurrenceScheduler.setRunning(false)
    }

    func setActive(_ isActive: Bool) {
        if isActive == false { context.presentationRouter.saveOpenTaskDetail() }
        guard AppCloudSync.allowsUserWrites else { return }
        recurrenceScheduler.setRunning(isActive)
        guard isActive else { return }
        Task { await context.store.refreshForForeground() }
    }

    func open(_ url: URL) {
        guard pendingDeepLink.set(url) else { return }
        drainPendingDeepLink()
    }

    /// Runs the pending link; one that must wait for an open sheet stays
    /// pending unless a newer link arrived meanwhile.
    private func drainPendingDeepLink() {
        guard AppCloudSync.allowsUserWrites, context.store.taskRepository != nil,
              let url = pendingDeepLink.take()
        else { return }
        if context.store.handleDeepLink(url, presentationRouter: context.presentationRouter) == .deferred {
            pendingDeepLink.restore(url)
        }
    }
}
