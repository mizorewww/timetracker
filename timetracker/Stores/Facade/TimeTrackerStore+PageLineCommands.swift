import Foundation

extension TimeTrackerStore {
    var pageLines: [PageLine] {
        _ = pageLinesRevision
        return pageLineDomainStore.lines
    }

    /// Visible lines for `dayKey`, hiding (never deleting) any task line whose
    /// referenced `TaskNode` has not synced yet or was deleted/archived.
    func visiblePageLines(forDayKey dayKey: String) -> [PageLine] {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return pageLineDomainStore.lines(forDayKey: dayKey).filter { line in
            guard let taskID = line.taskID else { return true }
            return taskByID[taskID] != nil
        }
    }

    func hasPageActivity(forDayKey dayKey: String) -> Bool {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        return visiblePageLines(forDayKey: dayKey).contains { line in
            line.taskID != nil || line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    func isPageLineCompleted(_ line: PageLine) -> Bool {
        _ = pageLinesRevision
        _ = taskReadModelRevision
        guard line.kind == .task else { return false }
        if line.hasCustomStep {
            return line.completedAt != nil
        }
        if let taskID = line.taskID, let task = taskByID[taskID] {
            return task.isCompleted
        }
        return line.completedAt != nil
    }

    func savePageTextLine(
        id: UUID,
        dayKey: String,
        kind: PageLineKind,
        text: String,
        sortOrder: Double? = nil
    ) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).saveTextLine(
                id: id, dayKey: dayKey, kind: kind, text: text, sortOrder: sortOrder
            )
        }
    }

    func updatePageLineText(
        lineID: UUID,
        dayKey: String,
        kind: PageLineKind,
        text: String
    ) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).updateLineText(
                lineID: lineID, dayKey: dayKey, kind: kind, text: text
            )
        }
    }

    func setPageLineKind(
        lineID: UUID,
        dayKey: String,
        kind: PageLineKind,
        currentText: String
    ) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setKind(
                lineID: lineID, dayKey: dayKey, kind: kind, currentText: currentText
            )
        }
    }

    @discardableResult
    func linkExistingTaskToPage(
        dayKey: String,
        taskID: UUID,
        replacingEmptyLineID: UUID?,
        insertAfterLineID: UUID?
    ) throws -> UUID? {
        try performStoreCommand(
            eventsForOutcome: { $0 != nil ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).linkExistingTask(
                dayKey: dayKey,
                taskID: taskID,
                replacingEmptyLineID: replacingEmptyLineID,
                insertAfterLineID: insertAfterLineID
            )
        }
    }

    func setPageLineStepText(lineID: UUID, stepText: String?) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setStepText(
                lineID: lineID, stepText: stepText
            )
        }
    }

    func setPageLineEstimatedMinutes(lineID: UUID, minutes: Int?) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).setEstimatedMinutes(
                lineID: lineID, minutes: minutes
            )
        }
    }

    func togglePageLineCompletion(lineID: UUID) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).toggleCompletion(lineID: lineID)
        }
    }

    @discardableResult
    func deletePageLine(lineID: UUID) throws -> PageLineRecordSnapshot? {
        try performStoreCommand(
            eventsForOutcome: { $0 != nil ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).deleteLine(lineID: lineID)
        }
    }

    func restorePageLine(_ snapshot: PageLineRecordSnapshot) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).restoreLine(snapshot)
        }
    }

    func splitPageLine(
        lineID: UUID,
        dayKey: String,
        currentKind: PageLineKind,
        firstText: String,
        insertBefore: Bool = false,
        newLineID: UUID,
        newKind: PageLineKind,
        newText: String
    ) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).splitLine(
                lineID: lineID,
                dayKey: dayKey,
                currentKind: currentKind,
                firstText: firstText,
                insertBefore: insertBefore,
                newLineID: newLineID,
                newKind: newKind,
                newText: newText
            )
        }
    }

    func insertPastedPageLines(
        anchorLineID: UUID,
        dayKey: String,
        anchorKind: PageLineKind,
        updatedAnchorText: String,
        additionalLines: [(id: UUID, kind: PageLineKind, text: String)]
    ) throws {
        try performStoreCommand(eventsForOutcome: { $0 }) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).insertPastedLines(
                anchorLineID: anchorLineID,
                dayKey: dayKey,
                anchorKind: anchorKind,
                updatedAnchorText: updatedAnchorText,
                additionalLines: additionalLines
            )
        }
    }

    @discardableResult
    func mergePageLineIntoPrevious(
        lineID: UUID,
        previousLineID: UUID,
        mergedText: String
    ) throws -> PageLineRecordSnapshot? {
        try performStoreCommand(eventsForOutcome: \.events) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).mergeIntoPrevious(
                lineID: lineID,
                previousLineID: previousLineID,
                mergedText: mergedText
            )
        }.deleted
    }

    func reorderPageLines(dayKey: String, orderedLineIDs: [UUID]) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).reorderLines(
                dayKey: dayKey, orderedLineIDs: orderedLineIDs
            )
        }
    }

    @discardableResult
    func promotePageLineBefore(
        lineID: UUID,
        beforeLineID: UUID,
        dayKey: String
    ) throws -> [UUID]? {
        try performStoreCommand(
            eventsForOutcome: { $0 != nil ? [.pageLinesChanged] : [] }
        ) { session in
            try StoreScopedPageLineCommandCoordinator(session: session).promoteLineBefore(
                lineID: lineID,
                beforeLineID: beforeLineID,
                dayKey: dayKey
            )
        }
    }
}
