import Foundation
import SwiftUI

nonisolated struct TaskQuantityEntryEditorDraft: Equatable, Sendable {
    var amount: Int
    var recordedAt: Date

    var isValid: Bool {
        TaskQuantityPolicy.valueRange.contains(amount)
    }

    var validationMessage: String {
        TaskQuantityEntryMutationError.invalidAmount.localizedDescription
    }
}

nonisolated struct TaskQuantityEntryEditorRoute: Identifiable, Equatable, Sendable {
    let id = UUID()
    let taskID: UUID
    let unitLabel: String
    let initialDraft: TaskQuantityEntryEditorDraft
    /// The entry being edited; nil when adding one.
    let entry: TaskQuantityEntrySnapshot?

    init(detail: TaskQuantityDetailSnapshot, entry: TaskQuantityEntrySnapshot? = nil) {
        taskID = detail.progress.taskID
        unitLabel = detail.progress.unitLabel
        self.entry = entry
        initialDraft = TaskQuantityEntryEditorDraft(
            amount: entry?.amount ?? max(1, Int(detail.progress.remainingAmount)),
            recordedAt: entry?.recordedAt ?? Date()
        )
    }

    var isEditing: Bool {
        entry != nil
    }
}

struct TaskQuantityEntryEditorSheet: View {
    let store: TimeTrackerStore
    let route: TaskQuantityEntryEditorRoute
    @Environment(\.dismiss) private var dismiss
    @Environment(AppSceneFeedbackRouter.self) private var feedbackRouter
    @State private var draft: TaskQuantityEntryEditorDraft
    @State private var isDiscardConfirmationPresented = false
    @State private var isDeleteConfirmationPresented = false
    @FocusState private var isAmountFocused: Bool

    init(store: TimeTrackerStore, route: TaskQuantityEntryEditorRoute) {
        self.store = store
        self.route = route
        _draft = State(initialValue: route.initialDraft)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        TextField(
                            AppStrings.localized(
                                "task.quantity.entry.editor.amount"
                            ),
                            value: $draft.amount,
                            format: .number.grouping(.never)
                        )
                        .multilineTextAlignment(.trailing)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .focused($isAmountFocused)
                        .accessibilityIdentifier(
                            "task.detail.quantity.amount"
                        )
                    } label: {
                        Text(.app("task.quantity.entry.editor.amount"))
                    }
                    LabeledContent(
                        AppStrings.localized(
                            "task.quantity.entry.editor.unit"
                        ),
                        value: route.unitLabel
                    )
                    DatePicker(
                        AppStrings.localized(
                            "task.quantity.entry.editor.date"
                        ),
                        selection: $draft.recordedAt,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .accessibilityIdentifier("task.detail.quantity.date")

                    if draft.isValid == false {
                        TaskEditorInlineErrorMessage(
                            message: draft.validationMessage,
                            accessibilityIdentifier: "task.detail.quantity.validation"
                        )
                    }
                } header: {
                    Text(.app("task.quantity.entry.editor.section"))
                }

                if route.isEditing {
                    Section {
                        Button(role: .destructive) {
                            isDeleteConfirmationPresented = true
                        } label: {
                            Label(
                                AppStrings.localized(
                                    "task.quantity.entry.editor.delete"
                                ),
                                systemImage: "trash"
                            )
                        }
                        .accessibilityIdentifier(
                            "task.detail.quantity.delete"
                        )
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(
                AppStrings.localized(
                    route.isEditing
                        ? "task.quantity.entry.editor.editTitle"
                        : "task.quantity.entry.editor.addTitle"
                )
            )
            .appInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppStrings.cancel, action: requestCancel)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier(
                            "task.detail.quantity.cancel"
                        )
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppStrings.localized("common.save"), action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.isValid == false)
                        .accessibilityIdentifier(
                            "task.detail.quantity.save"
                        )
                }
                #if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(AppStrings.done) { isAmountFocused = false }
                        .accessibilityIdentifier("task.detail.quantity.keyboard.done")
                }
                #endif
            }
        }
        .platformSheetFrame(width: 480, height: 500)
        .presentationDetents([.large])
        .editorDiscardConfirmation(
            isPresented: $isDiscardConfirmationPresented,
            hasUnsavedChanges: draft != route.initialDraft,
            discard: dismiss.callAsFunction
        )
        .confirmationDialog(
            AppStrings.localized("task.quantity.entry.editor.deleteTitle"),
            isPresented: $isDeleteConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(
                AppStrings.localized(
                    "task.quantity.entry.editor.deleteConfirm"
                ),
                role: .destructive,
                action: delete
            )
            .accessibilityIdentifier(
                "task.detail.quantity.delete.confirm"
            )
            Button(AppStrings.cancel, role: .cancel) {}
        } message: {
            Text(.app("task.quantity.entry.editor.deleteMessage"))
        }
    }

    private func requestCancel() {
        isAmountFocused = false
        if draft == route.initialDraft {
            dismiss()
        } else {
            isDiscardConfirmationPresented = true
        }
    }

    private func save() {
        isAmountFocused = false
        let didCommit: Void? = feedbackRouter.perform {
            if let entry = route.entry {
                try store.updateTaskQuantityEntry(entry, amount: draft.amount, recordedAt: draft.recordedAt)
            } else {
                try store.recordTaskQuantity(
                    taskID: route.taskID,
                    amount: draft.amount,
                    recordedAt: draft.recordedAt
                )
            }
        }
        if didCommit != nil {
            dismiss()
        }
    }

    private func delete() {
        guard let entry = route.entry else { return }
        let didDelete: Void? = feedbackRouter.perform {
            try store.deleteTaskQuantityEntry(entry)
        }
        if didDelete != nil {
            dismiss()
        }
    }
}
