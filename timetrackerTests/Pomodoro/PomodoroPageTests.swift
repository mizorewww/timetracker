import Foundation
import SwiftData
import Testing
@testable import timetracker
import UIKit

@Suite(.serialized)
@MainActor
struct PomodoroPageTests {
    /// A run that only changes its phase is still the same object.
    @Test(arguments: [false, true])
    func thePageFollowsTheRunningPomodoro(endsBreak: Bool) async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Task", parentID: nil, deviceID: "test")
        context.insert(task)
        try context.save()
        _ = try StoreScopedPomodoroCommandCoordinator(
            session: .testHarness(context.container), nowProvider: { Date() - (endsBreak ? 1600 : 900) }
        ).start(taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 2)
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        let feedback = AppSceneFeedbackRouter()
        let page = PomodoroViewController(context: SceneContext(
            store: store, presentationRouter: AppPresentationRouter(feedbackRouter: feedback), feedbackRouter: feedback
        ))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: page)
        window.isHidden = false
        defer { window.isHidden = true }
        #expect(await eventually { page.cell(forRow: endsBreak ? "resume" : "phase") != nil })
        let phase = try PomodoroPhaseToken(run: #require(store.activePomodoroRun))

        if endsBreak {
            #expect(try store.resumeActivePomodoroAfterBreak(phase: phase))
            #expect(await eventually { page.cell(forRow: "resume") == nil })
            #expect(page.cell(forRow: "phase") != nil)
        } else {
            #expect(try store.cancelActivePomodoro(phase: phase))
            #expect(await eventually { page.cell(forRow: "phase") == nil })
        }
    }
}
