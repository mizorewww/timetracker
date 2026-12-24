import Foundation
import Observation

/// Saves the task page while its fields are edited.
@MainActor
@Observable
final class TaskDetailAutosaveController {
    enum Problem: Equatable {
        case invalid
        case failed(String)

        var message: String {
            switch self {
            case .invalid: AppStrings.localized("task.autosave.invalidNotSaved")
            case let .failed(message): message
            }
        }
    }

    /// Why the latest edits are not stored, or nil when nothing is lost.
    private(set) var problem: Problem?

    @ObservationIgnored private let session: TaskEditorSession
    @ObservationIgnored private let taskID: UUID
    @ObservationIgnored private var knownEdits: (draft: TaskEditorDraft, isUnsaved: Bool, isTaskShown: Bool)?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    init(session: TaskEditorSession, taskID: UUID) {
        self.session = session
        self.taskID = taskID
    }

    /// Saves in a moment, unless more is typed before.
    func scheduleSave() {
        let edits = (
            draft: session.draft,
            isUnsaved: session.hasUnsavedChanges,
            isTaskShown: session.store.isTaskDetailRouteValid(taskID)
        )
        if let knownEdits, knownEdits == edits { return }
        knownEdits = edits
        pendingSave?.cancel()
        problem = nil
        guard edits.isUnsaved, edits.isTaskShown else { return }
        guard session.isValid else {
            problem = .invalid
            return
        }
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled == false { self?.save() }
        }
    }

    /// Whether nothing is left unsaved.
    @discardableResult
    func save() -> Bool {
        pendingSave?.cancel()
        guard session.hasUnsavedChanges, session.store.isTaskDetailRouteValid(taskID) else {
            problem = nil
            return session.hasUnsavedChanges == false
        }
        guard session.isValid else {
            problem = .invalid
            return false
        }
        do {
            try session.save(selectsSavedTask: false)
            problem = nil
        } catch {
            problem = .failed(error.localizedDescription)
        }
        return problem == nil
    }
}
