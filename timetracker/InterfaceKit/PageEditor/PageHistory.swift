import UIKit

/// What was written on the pages of a scene, as steps of its window. A step knows its page
/// by what that shows and not by its view controller, so it outlives the page.
@MainActor
final class PageHistory {
    final class Step {
        let page: PageTarget
        var name: String
        let before: [PageEditorLine]
        private(set) var after: [PageEditorLine]
        /// Where it left the caret.
        private(set) var lineID: UUID?

        init(name: String, page: PageTarget, before: [PageEditorLine], after: [PageEditorLine], lineID: UUID? = nil) {
            self.lineID = lineID
            self.page = page
            self.name = name
            self.before = before
            self.after = after
        }

        func goOn(to after: [PageEditorLine], lineID: UUID?) {
            self.after = after
            self.lineID = lineID
        }

        /// What is typed in one go stays one step.
        func type(_ text: String, in lineID: UUID) {
            if let index = after.firstIndex(where: { $0.id == lineID }) { after[index].text = text }
        }
    }

    private let editors = NSHashTable<PageEditorViewController>.weakObjects()
    /// The task that each line was turned into. Taking that back takes the task away too.
    private var createdTasks: [UUID: UUID] = [:]

    func add(_ editor: PageEditorViewController) {
        editors.add(editor)
    }

    func remember(_ created: Set<UUID>, for lines: [PageEditorLine], in store: TimeTrackerStore) {
        for line in lines {
            // On a project page the line is the task.
            let taskID = store.pageLine(id: line.id)?.taskID ?? line.id
            if created.contains(taskID) { createdTasks[line.id] = taskID }
        }
    }

    /// With a `message`, `host` shows a toast that offers to take the step back.
    func record(_ step: Step, in context: SceneContext, toastIn host: UIViewController? = nil, message: String? = nil) {
        let undo = { self.takeBack(step, in: context) }
        if let host, let message {
            UndoToast.show(in: host, message: message, actionName: step.name, allowsRedo: true, undo: undo)
        } else {
            context.undoManager?.record(name: step.name, owner: step, allowsRedo: true, retainOwner: true, handler: undo)
        }
    }

    /// The step that a change of a line without text belongs to: the one that put the caret
    /// there. A step of its own would take back nothing that can be seen.
    func step(ofBlankLine id: UUID?, on page: PageTarget, showing lines: [PageEditorLine], in context: SceneContext) -> Step? {
        guard let id, let undoManager = context.undoManager, !undoManager.isUndoing, !undoManager.isRedoing,
              let step = undoManager.topRetainedOwner as? Step, step.page == page, step.lineID == id,
              lines.first(where: { $0.id == id })?.isBlank == true, step.after.hasSamePersistedContent(as: lines)
        else { return nil }
        return step
    }

    /// `target` with the tasks that its lines have become since, and the tasks that undo takes
    /// away with `lines`. Redo may just take a line off the page again.
    func resolve(
        _ target: [PageEditorLine], from lines: [PageEditorLine], isUndo: Bool
    ) -> (lines: [PageEditorLine], discarding: Set<UUID>) {
        let made = lines.reduce(into: [UUID: UUID]()) { made, line in
            if let taskID = line.taskID, createdTasks[line.id] == taskID { made[line.id] = taskID }
        }
        let target = target.map { line in
            guard line.kind == .task, line.taskID == nil, !line.isBlank else { return line }
            var line = line
            line.taskID = made[line.id]
            return line
        }
        return (target, isUndo ? Set(made.values).subtracting(target.compactMap(\.taskID)) : [])
    }

    private func takeBack(_ step: Step, in context: SceneContext) -> UndoStepOutcome {
        let open = editors.allObjects.filter { $0.page == step.page }
        if let editor = open.first(where: \.isVisibleOnScreen) ?? open.first {
            editor.restore(step)
        } else if save(step, in: context) == false {
            return .failed
        }
        return .undone
    }

    /// Writes the step to the page that is not open any more.
    private func save(_ step: Step, in context: SceneContext) -> Bool {
        let lines = step.after.map { line in
            guard line.kind == .task, line.taskID == nil else { return line }
            var line = line
            line.taskID = createdTasks[line.id]
            return line
        }
        let (target, discarding) = resolve(
            step.before.cleaningEmptyDrafts(keeping: nil), from: lines, isUndo: context.undoManager?.isUndoing == true
        )
        guard let created = context.feedbackRouter.perform({
            try context.store.savePageLines(page: step.page, from: lines, to: target, editing: nil, discarding: discarding)
        }) else { return false }
        remember(created, for: target, in: context.store)
        record(Step(name: step.name, page: step.page, before: step.after, after: target), in: context)
        return true
    }

    static func name(of page: PageTarget, in store: TimeTrackerStore) -> String {
        switch page {
        case let .day(key):
            let day = TaskRecurrenceDayKey.date(from: key, timeZone: Calendar.current.timeZone) ?? Date()
            return String(format: AppStrings.localized("undo.page.diaryFormat"), DayPageViewController.undoDayText(for: day))
        case let .project(taskID):
            return store.task(for: taskID)?.title ?? ""
        }
    }
}
