import Foundation
import SwiftData
import Testing
@testable import timetracker
import UIKit

@MainActor
func makeTestContext() throws -> ModelContext {
    let schema = TimeTrackerModelRegistry.currentSchema
    let configuration = ModelConfiguration(
        "TimeTrackerTests-\(UUID().uuidString)",
        schema: schema,
        isStoredInMemoryOnly: true,
        cloudKitDatabase: .none
    )
    let container = try ModelContainer(
        for: schema,
        migrationPlan: TimeTrackerMigrationPlan.self,
        configurations: [configuration]
    )
    return ModelContext(container)
}

/// History and failing saves need a store on disk. SwiftData may close its
/// files late, so they are left to the system's cleanup.
@MainActor
func makeDiskContainer(at url: URL? = nil, allowsSave: Bool = true) throws -> ModelContainer {
    let directory = FileManager.default.temporaryDirectory.appending(
        path: "TimeTrackerTestStore-\(UUID().uuidString)", directoryHint: .isDirectory
    )
    if url == nil {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let schema = TimeTrackerModelRegistry.currentSchema
    return try ModelContainer(
        for: schema,
        migrationPlan: TimeTrackerMigrationPlan.self,
        configurations: [ModelConfiguration(
            "TimeTrackerTests-\(UUID().uuidString)",
            schema: schema,
            url: url ?? directory.appending(path: "test.store"),
            allowsSave: allowsSave,
            cloudKitDatabase: .none
        )]
    )
}

/// A seeded store in which every later save fails.
@MainActor
func makeReadOnlyContainer(seed: (ModelContext) throws -> Void) throws -> ModelContainer {
    func makeSeededStore() throws -> URL? {
        let container = try makeDiskContainer()
        let context = ModelContext(container)
        try seed(context)
        try context.save()
        return container.configurations.first?.url
    }
    let url = try #require(try makeSeededStore())
    return try makeDiskContainer(at: url, allowsSave: false)
}

/// Shows a page the way a scene does; hide the window when done.
@MainActor
func showInWindow(_ rootViewController: UIViewController) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = rootViewController
    window.isHidden = false
    return window
}

extension SceneContext {
    init(testing store: TimeTrackerStore) {
        let feedback = AppSceneFeedbackRouter()
        self.init(
            store: store,
            presentationRouter: AppPresentationRouter(feedbackRouter: feedback),
            feedbackRouter: feedback
        )
    }
}

/// Looks again and again until `condition` holds or `timeout` elapses, then
/// returns the final evaluation. The run loop must get to rest in between:
/// UIKit finishes a presentation only then, which yielding alone keeps off.
@MainActor
func eventually(
    timeout: Duration = .seconds(10),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while condition() == false, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

extension TimeTrackerStore {
    /// Edits a task as its page does.
    func editTask(
        _ taskID: UUID, selectsSavedTask: Bool = true, _ change: (inout TaskEditorDraft) -> Void
    ) throws {
        let stored = try editorDraft(for: #require(task(for: taskID)))
        var draft = stored
        change(&draft)
        try saveTaskDraft(draft, from: stored, selectsSavedTask: selectsSavedTask)
    }
}
