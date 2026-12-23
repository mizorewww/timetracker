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
        isValid(checklistItems: draft.checklistItems.filter { $0.existingID != nil || $0.isBlank == false })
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

    private func mergeChecklistVisualChanges(
        from latestDraft: TaskEditorDraft
    ) -> Bool {
        let latestByExistingID = latestDraft.checklistItems.reduce(
            into: [UUID: ChecklistEditorDraft]()
        ) { result, item in
            guard let existingID = item.existingID else { return }
            result[existingID] = item
        }
        let baselineByExistingID = sessionBaseline.checklistItems.reduce(
            into: [UUID: ChecklistEditorDraft]()
        ) { result, item in
            guard let existingID = item.existingID else { return }
            result[existingID] = item
        }
        guard latestByExistingID.count == latestDraft.checklistItems.count,
              baselineByExistingID.count ==
              sessionBaseline.checklistItems.count,
              Set(latestByExistingID.keys) ==
              Set(baselineByExistingID.keys),
              draft.checklistItems.allSatisfy({
                  // One typed just now has nothing to merge yet.
                  guard let existingID = $0.existingID else { return true }
                  return latestByExistingID[existingID] != nil &&
                      baselineByExistingID[existingID] != nil
              })
        else {
            return false
        }

        var rebasedDraft = draft
        for index in rebasedDraft.checklistItems.indices {
            let visibleItem = rebasedDraft.checklistItems[index]
            guard let existingID = visibleItem.existingID else { continue }
            guard let oldItem = baselineByExistingID[existingID],
                  let latestItem = latestByExistingID[existingID]
            else {
                return false
            }
            let userEditedVisual =
                visibleItem.iconName != oldItem.iconName ||
                visibleItem.colorHex != oldItem.colorHex
            if userEditedVisual == false {
                rebasedDraft.checklistItems[index].iconName =
                    latestItem.iconName
                rebasedDraft.checklistItems[index].colorHex =
                    latestItem.colorHex
            }
        }
        rebasedDraft.baseline = latestDraft.baseline

        var rebasedSessionBaseline = sessionBaseline
        for index in rebasedSessionBaseline.checklistItems.indices {
            guard let existingID =
                rebasedSessionBaseline.checklistItems[index].existingID,
                let latestItem = latestByExistingID[existingID]
            else {
                return false
            }
            rebasedSessionBaseline.checklistItems[index].iconName =
                latestItem.iconName
            rebasedSessionBaseline.checklistItems[index].colorHex =
                latestItem.colorHex
        }
        rebasedSessionBaseline.baseline = latestDraft.baseline

        draft = rebasedDraft
        sessionBaseline = rebasedSessionBaseline
        parentCandidates = Self.parentCandidates(
            for: rebasedDraft,
            store: store
        )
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
        // An item added on this page keeps the ID its row and its buttons use.
        let rowIDs = draft.checklistItems.reduce(into: [UUID: UUID]()) { result, item in
            if let existingID = item.existingID { result[existingID] = item.id }
        }
        var latestDraft = latestDraft
        for index in latestDraft.checklistItems.indices {
            let id = latestDraft.checklistItems[index].id
            latestDraft.checklistItems[index].id = rowIDs[id] ?? id
        }
        draft = latestDraft
        sessionBaseline = latestDraft
        parentCandidates = Self.parentCandidates(for: latestDraft, store: store)
        pendingReloadDraft = nil
        preCompletionChecklistIndices.removeAll()
    }

    func finishAutosaveRebase(
        visibleDraft: TaskEditorDraft,
        savedBaseline: TaskEditorDraft
    ) {
        sessionBaseline = savedBaseline
        parentCandidates = Self.parentCandidates(for: visibleDraft, store: store)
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
