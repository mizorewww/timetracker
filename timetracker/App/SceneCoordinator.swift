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
    private var isActive = false
    private var isReady = false
    private var stateTask: Task<Void, Never>?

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
        let store = context.store
        let router = context.presentationRouter
        stateTask = Task { [weak self] in
            let states = Observations {
                (isWritable: store.persistenceWriteSafety == .ready, sheetID: router.sheet?.id)
            }
            for await state in states {
                self?.update(isWritable: state.isWritable)
                if state.sheetID == nil { self?.drainPendingDeepLink() }
            }
        }
    }

    func stop() {
        stateTask?.cancel()
        presenter.stop()
        update(isWritable: false)
    }

    func setActive(_ isActive: Bool) {
        self.isActive = isActive
        if isActive == false { context.presentationRouter.saveOpenTaskDetail() }
        recurrenceScheduler.setRunning(isReady && isActive)
        guard isActive, isReady, AppCloudSync.allowsUserWrites else { return }
        Task { await context.store.refreshForForeground() }
    }

    func open(_ url: URL) {
        guard pendingDeepLink.set(url) else { return }
        drainPendingDeepLink()
    }

    private func update(isWritable: Bool) {
        guard isWritable != isReady else { return }
        isReady = isWritable
        rootViewController.setReady(isWritable)
        recurrenceScheduler.setRunning(isReady && isActive)
        guard isWritable else { return }
        drainPendingDeepLink()
        context.store.materializeCurrentDailyTaskRecurrences()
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
