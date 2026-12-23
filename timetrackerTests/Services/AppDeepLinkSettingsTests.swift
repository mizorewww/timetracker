import Foundation
import Testing
@testable import timetracker

@MainActor
struct AppDeepLinkSettingsTests {
    private let settingsURL = URL(string: "timetracker://open/settings")!

    @Test
    func settingsLinkPresentsSettingsWithoutChangingThePage() {
        let store = makeTestStore()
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
        let store = makeTestStore()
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
