import SwiftUI

struct TaskInfoEditorSection: View {
    let store: TimeTrackerStore
    @Binding var draft: TaskEditorDraft
    let validation: TaskEditorValidation
    let parentCandidates: [TaskNode]
    var showsTitleField = true
    let focusedTextField: FocusState<TaskEditorTextField?>.Binding
    let dismissInputFocus: () -> Void
    @State private var hasEditedTitle = false
    @State private var hasRequestedInitialTitleFocus = false

    var body: some View {
        let originalTask = draft.taskID.flatMap { store.task(for: $0) }
        let parentChangeBlocker = originalTask.flatMap {
            store.parentChangeBlocker(for: $0)
        }

        Section {
            if showsTitleField {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(AppStrings.localized("editor.task.name"), text: $draft.title)
                        .focused(focusedTextField, equals: .title)
                        .submitLabel(.done)
                        .onSubmit {
                            focusedTextField.wrappedValue = nil
                        }
                        .accessibilityHint(visibleTitleError?.localizedDescription ?? "")
                        .accessibilityIdentifier("task.editor.title.field")
                    if let visibleTitleError {
                        TaskEditorInlineValidationMessage(
                            error: visibleTitleError,
                            accessibilityIdentifier: "task.editor.title.error"
                        )
                    }
                }
            }
            TaskParentPickerRow(
                selection: $draft.parentID,
                options: parentOptions,
                changeBlocker: parentChangeBlocker
            )
            if draft.parentID == nil {
                TaskCategoryPickerRow(
                    selection: $draft.categoryID,
                    options: categoryOptions
                )
            }
            VStack(alignment: .leading, spacing: 6) {
                SymbolColorPickerRow(
                    pickerAccessibilityIdentifier: "symbol.picker.open.task",
                    onOpen: dismissInputFocus,
                    symbolName: $draft.iconName,
                    colorHex: $draft.colorHex
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(AppStrings.localized("editor.task.symbolColor"))
        } header: {
            Text(AppStrings.localized("editor.task.info"))
        } footer: {
            if inheritedCategoryHint != nil || parentChangeBlocker != nil {
                TaskHierarchyEditorHints(
                    inheritedCategory: inheritedCategoryHint,
                    parentChangeBlocker: parentChangeBlocker
                )
            }
        }
        .task {
            guard showsTitleField,
                  draft.taskID == nil,
                  hasRequestedInitialTitleFocus == false else { return }
            hasRequestedInitialTitleFocus = true
            focusedTextField.wrappedValue = .title
        }
        .onChange(of: draft.title) {
            hasEditedTitle = true
        }
    }

    private var visibleTitleError: MissingNameError? {
        draft.taskID == nil && hasEditedTitle == false ? nil : validation.titleError
    }

    private var inheritedCategoryHint: TaskInheritedCategoryHint? {
        guard let parentID = draft.parentID,
              let parent = store.task(for: parentID),
              let category = store.effectiveCategory(for: parent)
        else {
            return nil
        }
        return TaskInheritedCategoryHint(
            title: category.title,
            iconName: category.iconName ?? "square.grid.2x2",
            colorHex: category.colorHex
        )
    }

    private var categoryOptions: [TaskCategoryPickerOption] {
        store.taskCategories.map {
            TaskCategoryPickerOption(
                id: $0.id,
                title: $0.title,
                iconName: $0.iconName ?? "square.grid.2x2",
                colorHex: $0.colorHex
            )
        }
    }

    private var parentOptions: [TaskParentPickerOption] {
        parentCandidates.map { task in
            TaskParentPickerOption(
                id: task.id,
                title: store.taskIdentityPresentation(for: task).fullPath,
                isAvailable: store.isTaskEligibleAsParent(task)
            )
        }
    }
}
