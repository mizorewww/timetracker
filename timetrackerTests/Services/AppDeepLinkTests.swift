import Foundation
import Testing
@testable import timetracker

@MainActor
struct AppDeepLinkTests {
    private let settingsURL = URL(string: "timetracker://open/settings")!

    @Test
    func aLinkRunsOnlyWhenItIsExactlyOneOfTheApps() {
        let id = UUID()
        let actions: [(String, AppDeepLinkAction?)] = [
            ("open/today", .open(.today)),
            ("timer/start", .startTimerPicker),
            ("timer/start?taskID=\(id)", .startTimer(id, source: .timer)),
            ("timer/start?taskID=\(id)&source=widget", .startTimer(id, source: .widget)),
            ("timer/start?taskID=\(id)&source=other", nil),
            ("timer/start?taskID=\(id)&taskID=\(id)", nil),
            ("timer/start?taskID=1", nil),
            ("timer/stop", .stopTimer(nil)),
            ("timer/stop?segmentID=\(id)", .stopTimer(.segment(id))),
            ("timer/stop?taskID=\(id)", .stopTimer(.task(id))),
            ("timer/stop?segmentID=\(id)&taskID=\(id)", nil),
            ("task/new", .newTask),
            ("task/\(id)", .openTask(id)),
            ("task/\(id)?confirmed=1", nil),
            ("task/\(id)/delete", nil),
        ]
        for (link, action) in actions {
            #expect(AppDeepLinkRouter().action(for: URL(string: "timetracker://\(link)")!) == action, "\(link)")
        }
    }

    @Test
    func settingsLinkPresentsSettingsWithoutChangingThePage() {
        let store = TimeTrackerStore()
        store.desktopDestination = .tasks
        let router = AppPresentationRouter(feedbackRouter: AppSceneFeedbackRouter())

        let disposition = store.handleDeepLink(settingsURL, presentationRouter: router)

        #expect(disposition == .handled)
        guard case .settings? = router.sheet?.content else {
            Issue.record("The settings link did not present Settings.")
            return
        }
        #expect(store.desktopDestination == .tasks)
    }

    @Test
    func settingsLinkWaitsWhileAnotherSheetIsPresented() {
        let store = TimeTrackerStore()
        let router = AppPresentationRouter(feedbackRouter: AppSceneFeedbackRouter())
        router.present(.startTaskPicker)

        let disposition = store.handleDeepLink(settingsURL, presentationRouter: router)

        #expect(disposition == .deferred)
        guard case .startTaskPicker? = router.sheet?.content else {
            Issue.record("The settings link replaced the presented sheet.")
            return
        }
    }

    @Test
    func pendingDeepLinkKeepsNewestValidLinkAndRestoreDoesNotOverwriteNewer() {
        let tasks = URL(string: "timetracker://open/tasks")!
        let inbox = URL(string: "timetracker://open/inbox")!
        let pending = PendingDeepLink()

        #expect(pending.set(tasks))
        #expect(pending.set(inbox))
        #expect(pending.set(URL(string: "https://example.com")!) == false)
        pending.restore(tasks)

        #expect(pending.take() == inbox)
        #expect(pending.take() == nil)
        pending.restore(tasks)
        #expect(pending.take() == tasks)
    }
}
