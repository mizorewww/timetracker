import SwiftData
import UIKit

/// What every screen of a scene is built from.
struct SceneContext {
    let store: TimeTrackerStore
    let presentationRouter: AppPresentationRouter
    let feedbackRouter: AppSceneFeedbackRouter
    weak var undoManager: UndoManager?
    let pageHistory = PageHistory()
    let timerHistory = TimerHistory()
}

/// Owns one scene: its store, its root controller and everything that runs
/// with the scene's lifecycle.
final class SceneCoordinator {
    let context: SceneContext
    let rootViewController: RootViewController
    private let presenter: ScenePresenter
    private let pendingDeepLink = PendingDeepLink()
    private var sheetTask: Task<Void, Never>?
    private var newDayTask: Task<Void, Never>?

    init(undoManager: UndoManager? = nil) {
        let feedbackRouter = AppSceneFeedbackRouter()
        context = SceneContext(
            store: TimeTrackerStore(),
            presentationRouter: AppPresentationRouter(feedbackRouter: feedbackRouter),
            feedbackRouter: feedbackRouter,
            undoManager: undoManager
        )
        rootViewController = RootViewController(context: context)
        presenter = ScenePresenter(context: context, host: rootViewController, showsFeedback: true)
        // Quitting on the Mac need not deactivate the scene first.
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveBeforeTermination), name: UIApplication.willTerminateNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil
        )
    }

    @objc private func saveBeforeTermination() {
        // Every field saves when it ends, in a sheet as well.
        rootViewController.viewIfLoaded?.window?.endEditing(true)
        context.store.finishRecentlyStoppedTimer(saveDraft: true)
        handleDidEnterBackground()
        context.presentationRouter.saveOpenTaskDetail()
    }

    @objc private func handleDidEnterBackground() {
        // A note that is being typed goes on after the app comes back.
        if context.store.recentlyStoppedDraftNote == nil { context.store.finishRecentlyStoppedTimer(saveDraft: false) }
        context.timerHistory.changedAt = Date()
    }

    func start() {
        presenter.start()
        context.feedbackRouter.perform {
            try context.store.configureIfNeeded(context: AppModelContainerFactory.shared.mainContext)
        }
        context.store.onOutsideTimerChange = { [weak self] in self?.context.recordOutsideTimerChange() }
        // The widget may have started the app without a window.
        context.recordOutsideTimerChange()
        rootViewController.showContent()
        guard AppCloudSync.allowsUserWrites else { return }
        let router = context.presentationRouter
        UnfinishedDrafts.resume(in: context)
        sheetTask = Task { [weak self] in
            // A link that must wait for an open sheet runs when it closes.
            for await sheetID in Observations({ router.sheet?.id }) where sheetID == nil {
                self?.drainPendingDeepLink()
            }
        }
        context.store.materializeCurrentTaskRecurrences()
    }

    func stop() {
        sheetTask?.cancel()
        newDayTask?.cancel()
        presenter.stop()
    }

    func setActive(_ isActive: Bool) {
        if isActive == false { context.presentationRouter.saveOpenTaskDetail() }
        guard AppCloudSync.allowsUserWrites else { return }
        newDayTask?.cancel()
        guard isActive else { return }
        let store = context.store
        newDayTask = Task {
            for await _ in SystemClockChanges.stream() { store.materializeCurrentTaskRecurrences() }
        }
        Task { await store.refreshForForeground() }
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
