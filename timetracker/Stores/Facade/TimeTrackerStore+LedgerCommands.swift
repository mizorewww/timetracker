import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func saveManualTimeDraft(_ draft: ManualTimeDraft) throws -> RecordChange {
        guard let taskID = draft.taskID else {
            throw StoreError.taskSelectionRequired
        }
        return try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0).addManualTime(draft: draft, taskID: taskID)
        }.recordChange ?? RecordChange()
    }

    @discardableResult
    func commitSegmentDraft(_ draft: SegmentEditorDraft) throws -> RecordChange {
        guard let taskID = draft.taskID else {
            throw StoreError.taskSelectionRequired
        }
        return try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0).update(draft: draft, taskID: taskID)
        }.recordChange ?? RecordChange()
    }

    @discardableResult
    func deleteSegment(_ segmentID: UUID, expectedBaseline: SegmentEditorDraftBaseline? = nil) throws -> RecordChange {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0)
                .delete(segmentID: segmentID, expectedBaseline: expectedBaseline)
        }.recordChange ?? RecordChange()
    }

    @discardableResult
    func setSegmentNote(_ segmentID: UUID, note: String?) throws -> RecordChange {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0)
                .setNote(segmentID: segmentID, note: note)
        }.recordChange ?? RecordChange()
    }

    @discardableResult
    func restoreRecordChange(_ change: RecordChange) throws -> Bool {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0).restore(change)
        }.events.isEmpty == false
    }

    /// A refused record command usually means that the record changed elsewhere,
    /// so its history is read again before the error reaches the editor.
    @discardableResult
    private func performRecordCommand(
        _ command: (StoreMutationSession) throws -> LedgerCommandResult
    ) throws -> LedgerCommandResult {
        do {
            return try performLedgerCommand(command)
        } catch {
            refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.ledgerHistory]))
            throw error
        }
    }
}
