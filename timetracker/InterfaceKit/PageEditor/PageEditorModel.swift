import UIKit

/// Value model for one line inside `PageEditor`. Deliberately date-agnostic so
/// both the Today diary page and future project pages share the same editor.
struct PageEditorLine: Identifiable, Hashable {
    struct SwapCandidate: Hashable {
        let lineID: UUID
        let title: String
    }

    struct TaskInfo: Hashable {
        let taskID: UUID?
        let isCompleted: Bool
        let accentColorHex: String?
        let hasCustomStep: Bool
        /// Secondary gray facts (parent/task name, estimate, last stop note).
        let metadataParts: [String]
        /// Why do this today (shown in full on Next Up, inline in gray on others).
        let reason: String?
        let isHighlightedNextUp: Bool
        let isRunning: Bool
        let runningSince: Date?
        let timerActionKind: TaskTimerActionKind?
        let swapCandidates: [SwapCandidate]
        /// Optional accessibility identifier when running.
        let runningAccessibilityIdentifier: String?
    }

    let id: UUID
    let kind: PageLineKind
    /// Editable primary text (line text, or task title when a task has no step).
    let text: String
    let taskInfo: TaskInfo?
    let sortOrder: Double
    /// True for a synthetic unsaved line (e.g. blank page or tail tap).
    var isDraft = false
}

/// Callbacks from `PageEditorViewController` back to the owning feature
/// (Today page, project page, etc.).
@MainActor
protocol PageEditorDelegate: AnyObject {
    func pageEditor(_ editor: PageEditorViewController, didChangeText text: String, for line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didSelectKind kind: PageLineKind, for line: PageEditorLine, currentText: String)
    func pageEditor(_ editor: PageEditorViewController, didRequestInsertExistingTaskAfter line: PageEditorLine?)
    func pageEditor(
        _ editor: PageEditorViewController,
        didSplitLine line: PageEditorLine,
        firstText: String,
        insertBefore: Bool,
        newLineID: UUID,
        newKind: PageLineKind,
        newText: String
    )
    func pageEditor(
        _ editor: PageEditorViewController,
        didPasteMultiLineAfter line: PageEditorLine,
        updatedAnchorText: String,
        additionalLines: [(id: UUID, kind: PageLineKind, text: String)]
    )
    func pageEditor(
        _ editor: PageEditorViewController,
        didMergeLine line: PageEditorLine,
        intoPrevious previous: PageEditorLine,
        mergedText: String
    )
    func pageEditor(_ editor: PageEditorViewController, didToggleTaskCompletion line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didTapTimerFor line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didRequestEditStep line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didRequestEditEstimate line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didRequestOpenTask line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didRequestRemoveLine line: PageEditorLine)
    func pageEditor(_ editor: PageEditorViewController, didSwapNextUp currentLine: PageEditorLine, with candidateLineID: UUID)
    func pageEditor(_ editor: PageEditorViewController, didReorderLines orderedLineIDs: [UUID])
}
