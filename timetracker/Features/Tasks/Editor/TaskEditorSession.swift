import Foundation
import Observation

@MainActor
@Observable
final class TaskEditorSession {
    @ObservationIgnored let store: TimeTrackerStore

    var draft: TaskEditorDraft
    private(set) var sessionBaseline: TaskEditorDraft
    private(set) var parentCandidates: [TaskNode]
    var pendingReloadDraft: TaskEditorDraft?

    init(store: TimeTrackerStore, initialDraft: TaskEditorDraft) {
        self.store = store
        draft = initialDraft
        sessionBaseline = initialDraft
        parentCandidates = Self.parentCandidates(for: initialDraft, store: store)
    }

    var titleError: MissingNameError? {
        UserText.singleLine(draft.title).isEmpty ? .task : nil
    }

    var hasUnsavedChanges: Bool {
        draft != sessionBaseline
    }

    var isPersistenceValid: Bool {
        isValid(checklistItems: draft.checklistItems)
    }

    /// Whether the draft can be saved once editing ends, which takes new
    /// checklist items without a title away.
    var isPersistenceValidAfterEditing: Bool {
        let savedIDs = Set(sessionBaseline.checklistItems.map(\.id))
        return isValid(checklistItems: draft.checklistItems.filter { savedIDs.contains($0.id) || $0.isBlank == false })
    }

    private func isValid(checklistItems: [ChecklistEditorDraft]) -> Bool {
        guard titleError == nil, (try? TaskProgressDraftPersistencePolicy.prepare(
            quantityGoal: draft.quantityGoal,
            dailyRecurrence: draft.dailyRecurrence,
            confirmsQuantityProgressReset: draft.confirmsQuantityProgressReset
        )) != nil else {
            return false
        }
        if draft.baseline?.quantityGoalMutationID != nil,
           draft.quantityGoal == nil,
           draft.confirmsQuantityProgressReset == false
        {
            return false
        }
        if let taskID = draft.taskID {
            // A goal changed elsewhere is not incomplete: saving finds the
            // draft outdated and offers the latest one.
            if case .incomplete = store.taskQuantityProgressReadState(for: taskID) {
                return false
            }
            if draft.dailyRecurrence != nil,
               store.isGeneratedRecurrenceTask(taskID: taskID)
            {
                return false
            }
            if draft.baseline?.recurrenceRuleMutationID == nil,
               draft.dailyRecurrence != nil,
               store.taskHasActiveWork(taskID: taskID)
            {
                return false
            }
        }
        return (try? ChecklistDraftPersistencePolicy.prepare(checklistItems)) != nil
    }

    func acceptLatestDraft(for taskID: UUID) {
        guard let task = store.task(for: taskID) else { return }
        replace(with: store.editorDraft(for: task))
    }

    /// Takes over a change made elsewhere. While a field is being edited its
    /// text stays, so only new checklist symbols are merged in.
    func synchronizeWithStoreIfClean(
        taskID: UUID,
        sourceBaseline: TaskEditorDraftBaseline?,
        parentCandidateIDs: [UUID],
        isEditing: Bool = false
    ) {
        if sourceBaseline != sessionBaseline.baseline,
           let task = store.task(for: taskID)
        {
            let latestDraft = store.editorDraft(for: task)
            if Self.hasOnlyChecklistVisualChanges(
                from: sessionBaseline.baseline,
                to: latestDraft.baseline
            ), mergeChecklistVisualChanges(from: latestDraft) {
                return
            }
        }
        guard hasUnsavedChanges == false, isEditing == false else { return }
        guard sourceBaseline != sessionBaseline.baseline else {
            guard parentCandidateIDs != parentCandidates.map(\.id) else {
                return
            }
            parentCandidates = Self.parentCandidates(
                for: draft,
                store: store
            )
            return
        }
        acceptLatestDraft(for: taskID)
    }

    private func mergeChecklistVisualChanges(from latestDraft: TaskEditorDraft) -> Bool {
        let latest = Dictionary(uniqueKeysWithValues: latestDraft.checklistItems.map { ($0.id, $0) })
        let old = Dictionary(uniqueKeysWithValues: sessionBaseline.checklistItems.map { ($0.id, $0) })
        guard Set(latest.keys) == Set(old.keys) else { return false }

        for index in draft.checklistItems.indices {
            let item = draft.checklistItems[index]
            // One added just now has nothing to merge, and a symbol chosen here stays.
            guard let latestItem = latest[item.id], let oldItem = old[item.id],
                  item.iconName == oldItem.iconName, item.colorHex == oldItem.colorHex
            else { continue }
            draft.checklistItems[index].iconName = latestItem.iconName
            draft.checklistItems[index].colorHex = latestItem.colorHex
        }
        for index in sessionBaseline.checklistItems.indices {
            guard let latestItem = latest[sessionBaseline.checklistItems[index].id] else { continue }
            sessionBaseline.checklistItems[index].iconName = latestItem.iconName
            sessionBaseline.checklistItems[index].colorHex = latestItem.colorHex
        }
        draft.baseline = latestDraft.baseline
        sessionBaseline.baseline = latestDraft.baseline
        parentCandidates = Self.parentCandidates(for: draft, store: store)
        pendingReloadDraft = nil
        return true
    }

    private static func hasOnlyChecklistVisualChanges(
        from oldBaseline: TaskEditorDraftBaseline?,
        to newBaseline: TaskEditorDraftBaseline?
    ) -> Bool {
        guard let oldBaseline, let newBaseline,
              oldBaseline.checklistVisualMutationIDs !=
              newBaseline.checklistVisualMutationIDs
        else {
            return false
        }
        return oldBaseline.taskMutationID == newBaseline.taskMutationID &&
            oldBaseline.checklistItemMutationIDs ==
            newBaseline.checklistItemMutationIDs &&
            oldBaseline.categoryAssignmentMutationID ==
            newBaseline.categoryAssignmentMutationID &&
            oldBaseline.quantityGoalMutationID ==
            newBaseline.quantityGoalMutationID &&
            oldBaseline.recurrenceRuleMutationID ==
            newBaseline.recurrenceRuleMutationID &&
            oldBaseline.quantityEntryRevision ==
            newBaseline.quantityEntryRevision
    }

    func reloadLatestDraft() {
        guard let latestDraft = pendingReloadDraft else { return }
        replace(with: latestDraft)
    }

    /// Loads what replaces a draft that autosave could not commit because the
    /// stored task moved on. A task that no longer exists has no latest draft
    /// to offer; its detail closes when the route becomes invalid.
    func prepareLatestDraft() {
        guard let taskID = draft.taskID,
              let latestTask = store.task(for: taskID)
        else {
            return
        }
        pendingReloadDraft = store.editorDraft(for: latestTask)
    }

    /// Original draft indices of checklist items before they were completed,
    /// so uncompleting restores their place. Cleared when the draft reloads.
    var preCompletionChecklistIndices: [UUID: Int] = [:]

    func replace(with latestDraft: TaskEditorDraft) {
        draft = latestDraft
        sessionBaseline = latestDraft
        parentCandidates = Self.parentCandidates(for: latestDraft, store: store)
        pendingReloadDraft = nil
        preCompletionChecklistIndices.removeAll()
    }

    func finishAutosaveRebase(savedBaseline: TaskEditorDraft) {
        sessionBaseline = savedBaseline
        parentCandidates = Self.parentCandidates(for: draft, store: store)
        pendingReloadDraft = nil
    }

    private static func parentCandidates(
        for draft: TaskEditorDraft,
        store: TimeTrackerStore
    ) -> [TaskNode] {
        var candidates = store.validParentTasks(for: draft.taskID)
        if let currentParentID = draft.parentID,
           let currentParent = store.task(for: currentParentID),
           candidates.contains(where: { $0.id == currentParentID }) == false
        {
            candidates.append(currentParent)
        }
        return candidates
    }
}
