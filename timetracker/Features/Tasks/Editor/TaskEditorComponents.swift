import SwiftUI

enum TaskEditorTextField: Hashable {
    case title
    case notes
    case quantityTarget
    case quantityUnit
}

struct TaskEditorForm: View {
    let store: TimeTrackerStore
    @Binding var draft: TaskEditorDraft
    let validation: TaskEditorValidation
    let parentCandidates: [TaskNode]
    let focusedTextField: FocusState<TaskEditorTextField?>.Binding
    let focusedChecklistDraftID: FocusState<UUID?>.Binding
    let orderedChecklistIndices: [Int]
    let toggleChecklistItem: (UUID) -> Void
    let deleteChecklistItem: (UUID) -> Void
    let moveChecklistItems: (IndexSet, Int) -> Void
    let addChecklistItem: (Int?) -> Void
    var showsTitleField = true
    var notesInteractionStyle: TaskNotesInteractionStyle = .editor

    var body: some View {
        Form {
            TaskEditorSections(
                store: store,
                draft: $draft,
                validation: validation,
                parentCandidates: parentCandidates,
                focusedTextField: focusedTextField,
                focusedChecklistDraftID: focusedChecklistDraftID,
                orderedChecklistIndices: orderedChecklistIndices,
                toggleChecklistItem: toggleChecklistItem,
                deleteChecklistItem: deleteChecklistItem,
                moveChecklistItems: moveChecklistItems,
                addChecklistItem: addChecklistItem,
                showsTitleField: showsTitleField,
                notesInteractionStyle: notesInteractionStyle
            )
        }
        .formStyle(.grouped)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .accessibilityIdentifier("task.editor")
    }
}

struct TaskEditorSections: View {
    let store: TimeTrackerStore
    @Binding var draft: TaskEditorDraft
    let validation: TaskEditorValidation
    let parentCandidates: [TaskNode]
    let focusedTextField: FocusState<TaskEditorTextField?>.Binding
    let focusedChecklistDraftID: FocusState<UUID?>.Binding
    let orderedChecklistIndices: [Int]
    let toggleChecklistItem: (UUID) -> Void
    let deleteChecklistItem: (UUID) -> Void
    let moveChecklistItems: (IndexSet, Int) -> Void
    let addChecklistItem: (Int?) -> Void
    var showsTitleField = true
    var notesInteractionStyle: TaskNotesInteractionStyle = .editor

    var body: some View {
        TaskInfoEditorSection(
            store: store,
            draft: $draft,
            validation: validation,
            parentCandidates: parentCandidates,
            showsTitleField: showsTitleField,
            focusedTextField: focusedTextField,
            dismissInputFocus: {
                focusedTextField.wrappedValue = nil
                focusedChecklistDraftID.wrappedValue = nil
            }
        )
        TaskPlanEditorSection(draft: $draft)
        TaskQuantityEditorSection(
            store: store,
            draft: $draft,
            focusedTextField: focusedTextField
        )
        TaskRecurrenceEditorSection(
            draft: $draft,
            isGeneratedTask: isGeneratedRecurrenceTask,
            isCreationBlockedByActiveWork: isRecurrenceCreationBlockedByActiveWork
        )
        TaskChecklistEditorSection(
            checklistItems: $draft.checklistItems,
            focusedChecklistDraftID: focusedChecklistDraftID,
            orderedChecklistIndices: orderedChecklistIndices,
            toggleChecklistItem: toggleChecklistItem,
            deleteChecklistItem: deleteChecklistItem,
            moveChecklistItems: moveChecklistItems,
            addChecklistItem: addChecklistItem
        )
        TaskNotesEditorSection(
            notes: $draft.notes,
            interactionStyle: notesInteractionStyle,
            focusedTextField: focusedTextField
        )
    }

    private var isGeneratedRecurrenceTask: Bool {
        guard let taskID = draft.taskID else { return false }
        return store.isGeneratedRecurrenceTask(taskID: taskID)
    }

    private var isRecurrenceCreationBlockedByActiveWork: Bool {
        guard draft.baseline?.recurrenceRuleMutationID == nil,
              let taskID = draft.taskID
        else {
            return false
        }
        return store.taskHasActiveWork(taskID: taskID)
    }
}

struct TaskEditorValidation: Equatable {
    let titleError: MissingNameError?

    init(title: String) {
        titleError = UserText.singleLine(title).isEmpty ? .task : nil
    }

    var isValid: Bool {
        titleError == nil
    }
}

struct TaskEditorInlineValidationMessage: View {
    let error: MissingNameError
    let accessibilityIdentifier: String

    var body: some View {
        TaskEditorInlineErrorMessage(
            message: error.localizedDescription,
            accessibilityIdentifier: accessibilityIdentifier
        )
        .accessibilityLabel(error.localizedDescription)
    }
}

struct TaskEditorInlineErrorMessage: View {
    let message: String
    let accessibilityIdentifier: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.footnote)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(message)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}
