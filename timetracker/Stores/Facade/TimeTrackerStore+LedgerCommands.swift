import Foundation
import SwiftData

extension TimeTrackerStore {
    func saveManualTimeDraft(_ draft: ManualTimeDraft) throws {
        guard let taskID = draft.taskID else {
            throw StoreError.taskSelectionRequired
        }
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0).addManualTime(draft: draft, taskID: taskID)
        }
    }

    func commitSegmentDraft(_ draft: SegmentEditorDraft) throws {
        guard let taskID = draft.taskID else {
            throw StoreError.taskSelectionRequired
        }
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0).update(draft: draft, taskID: taskID)
        }
        if recentlyClassifiedSegment?.segmentID == draft.segmentID {
            recentlyClassifiedSegment = nil
        }
    }

    func deleteSegment(_ segmentID: UUID, expectedBaseline: SegmentEditorDraftBaseline? = nil) throws {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0)
                .delete(segmentID: segmentID, expectedBaseline: expectedBaseline)
        }
    }

    func moveSegmentBoundary(segmentID: UUID, edge: SegmentBoundaryEdge, to date: Date) throws {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0)
                .moveBoundary(segmentID: segmentID, edge: edge, to: date)
        }
    }

    func setSegmentNote(_ segmentID: UUID, note: String?) throws {
        try performRecordCommand {
            try StoreScopedSegmentCommandCoordinator(session: $0)
                .setNote(segmentID: segmentID, note: note)
        }
    }

    /// A refused record command usually means that the record changed elsewhere,
    /// so its history is read again before the error reaches the editor.
    private func performRecordCommand(
        _ command: (StoreMutationSession) throws -> LedgerCommandResult
    ) throws {
        do {
            try performLedgerCommand(command)
        } catch {
            refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.ledgerHistory]))
            throw error
        }
    }
}
