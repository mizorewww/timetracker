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
            session: StoreMutationSession(container: context.container), nowProvider: { Date() - (endsBreak ? 1600 : 900) }
        ).start(taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 2)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        let page = PomodoroViewController(context: SceneContext(testing: store))
        let window = try showInWindow(UINavigationController(rootViewController: page))
        defer { window.isHidden = true }
        #expect(await eventually { page.cell(forRow: endsBreak ? "resume" : "phase") != nil })
        let phase = try PomodoroPhaseToken(run: #require(store.activePomodoroRun))

        // The finished round counts while the session goes on.
        #expect(store.completedFocusRoundCount(now: Date() - 100) == (endsBreak ? 1 : 0))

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
