import UIKit

/// Inline document editor built on `ListViewController`.
/// Holds one `lines` array in memory and routes every edit through `settle()`, `adopt()`, and `edit(_:focus:)`.
class PageEditorViewController: ListViewController {
    private static let documentSectionID = "page.document"
    private nonisolated static let rowPrefix = "page.line."

    private struct RowContent: Hashable {
        let line: PageEditorLine
        let depth: Int
        let showPlaceholder: Bool
        let showChips: Bool
        let chipsRevision: UInt64
        let trailingTitles: [String]
        let menuTitles: [String]
        let swapTitles: [String]
    }

    let context: SceneContext
    var store: TimeTrackerStore { context.store }

    /// Tells that a line got the caret, or that none has it any more.
    var onEditingChange: ((Bool) -> Void)?

    private(set) var lines: [PageEditorLine] = []
    private var saved: [PageEditorLine] = []
    private var isDirty = false
    private var editingLine: UUID? {
        // Moving to another line ends one and begins the next, so look again when both are done.
        didSet { if (editingLine == nil) != (oldValue == nil) { viewIfLoaded?.setNeedsLayout() } }
    }

    private var pendingSave: Task<Void, Never>?
    private var typingLine: UUID?
    private var draggingLineID: UUID?
    /// The task each line was turned into here. Taking that back takes the task away too.
    private var createdTasks: [UUID: UUID] = [:]
    /// What lines turned into text were, so that turning one back does not create a second task.
    private var formerTasks: [UUID: PageEditorLine] = [:]

    private lazy var kindControl: UISegmentedControl = {
        let control = UISegmentedControl(items: [
            AppStrings.localized("page.toolbar.text"),
            AppStrings.localized("page.toolbar.heading"),
            AppStrings.localized("page.toolbar.task"),
        ])
        control.selectedSegmentIndex = 0
        control.addAction(UIAction { [weak self] _ in self?.didSelectKindSegment() }, for: .valueChanged)
        return control
    }()

    private var secondaryToolbarHandler: (() -> Void)?

    private lazy var secondaryToolbarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: AppStrings.localized("page.toolbar.existingTask"),
            style: .plain,
            target: self,
            action: #selector(runSecondaryToolbarAction)
        )
        item.accessibilityIdentifier = "page.toolbar.existingTask"
        return item
    }()

    private lazy var outdentToolbarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "decrease.indent"),
            primaryAction: UIAction { [weak self] _ in
                if let id = self?.editingLine { self?.didOutdent(id) }
            }
        )
        item.accessibilityLabel = AppStrings.localized("page.toolbar.outdent")
        item.accessibilityIdentifier = "page.toolbar.outdent"
        item.isEnabled = false
        return item
    }()

    private lazy var indentToolbarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "increase.indent"),
            primaryAction: UIAction { [weak self] _ in
                if let id = self?.editingLine { self?.didIndent(id) }
            }
        )
        item.accessibilityLabel = AppStrings.localized("page.toolbar.indent")
        item.accessibilityIdentifier = "page.toolbar.indent"
        item.isEnabled = false
        return item
    }()

    private lazy var editingToolbar: UIToolbar = {
        let bar = UIToolbar()
        let dismiss = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction: UIAction { [weak self] _ in self?.view.endEditing(true) })
        dismiss.accessibilityLabel = AppStrings.localized("page.toolbar.dismissKeyboard")
        let kind = UIBarButtonItem(customView: kindControl)
        kind.hidesSharedBackground = true
        bar.items = supportsIndentation
            ? [kind, outdentToolbarItem, indentToolbarItem, .flexibleSpace(), dismiss]
            : [kind, secondaryToolbarItem, .flexibleSpace(), dismiss]
        return bar
    }()

    /// A closing sheet asks for this; the caret stays in the line that has it.
    @discardableResult
    override func becomeFirstResponder() -> Bool {
        editingLine.flatMap(textView(for:))?.becomeFirstResponder() ?? super.becomeFirstResponder()
    }

    private var isBlankPlaceholder: Bool { saved.isEmpty && lines.count == 1 && lines[0].isEmptyDraft }

    init(context: SceneContext, appearance: UICollectionLayoutListConfiguration.Appearance = .insetGrouped) {
        self.context = context
        super.init(appearance: appearance)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        let blankView = UIView()
        blankView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTapOnBlank(_:))))
        collectionView.backgroundView = blankView
        NotificationCenter.default.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    /// The app may have been stopped with the caret still in a new task.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        settle()
    }

    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); settle() }
    @objc private func handleWillResignActive() { settle() }

    /// ⌘Z on another page must not change text that is out of sight.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        context.undoManager?.removeAllActions(withTarget: self)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isEditing = editingLine != nil
        guard isEditing != (bottomBar === editingToolbar) else { return }
        bottomBar = isEditing ? editingToolbar : nil
        onEditingChange?(isEditing)
        // The bar takes room from the list.
        if let editingLine { DispatchQueue.main.async { [weak self] in self?.revealLine(editingLine) } }
    }

    /// A row above that grows must not push the caret below the bar.
    override func updateProperties() {
        super.updateProperties()
        guard let editingLine else { return }
        let height = collectionView.contentSize.height
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            collectionView.layoutIfNeeded()
            if collectionView.contentSize.height != height { textView(for: editingLine)?.revealCaret() }
        }
    }

    // MARK: - Subclass Hooks

    var supportsIndentation: Bool { false }
    var showsAttributeChipsForEditingTask: Bool { false }
    var documentVerticalInsets: (top: CGFloat, bottom: CGFloat)? { nil }

    func storedLines() -> [PageEditorLine] { [] }
    @discardableResult func save(from _: [PageEditorLine], to _: [PageEditorLine], editing _: UUID?, discarding _: Set<UUID>) -> Set<UUID>? { [] }
    func actions(for _: PageEditorLine) -> [RowAction] { [] }
    func toolbarAction(for _: PageEditorLine) -> RowAction? { nil }
    func trailingSwipeActions(for _: PageEditorLine) -> [RowAction] { [] }
    func canConvertOrRemoveLine(_: PageEditorLine) -> Bool { true }
    func attributeChips(for _: PageEditorLine) -> PageLineAttributeChips? { nil }
    func toggleCompletion(_: PageEditorLine) {}
    func openTask(_: PageEditorLine) {}
    func pickExistingTask(then _: @escaping (UUID, String) -> Void) {}

    func toggleTimer(_ line: PageEditorLine) {
        guard let taskID = line.taskID, let task = store.task(for: taskID) else { return }
        let actionTask = store.rowActionTarget(for: task).actionTask
        context.toggleTimer(for: actionTask.id)
    }

    func startTimerAlongside(_ line: PageEditorLine) {
        guard let taskID = line.taskID, let task = store.task(for: taskID) else { return }
        context.start(store.rowActionTarget(for: task).actionTask, alongside: true)
    }

    // MARK: - Shared Helpers

    func taskTimerState(
        for task: TaskNode?,
        isCompleted: Bool,
        runningIdentifierPrefix: String? = nil
    ) -> (timerKind: TaskTimerActionKind?, runningSince: Date?, runningIdentifier: String?) {
        guard let task else { return (nil, nil, nil) }
        let active = store.activeSegment(for: task.id)
        let timerKind: TaskTimerActionKind? = active != nil
            ? .stop
            : (!isCompleted && store.isTaskAvailableForTracking(task) ? store.timerActionKind(for: task) : nil)
        let runningIdentifier = active != nil ? runningIdentifierPrefix.map { "\($0)\(task.id.uuidString)" } : nil
        return (timerKind, active?.startedAt, runningIdentifier)
    }

    func setCompletionWithUndo(
        isCompleted: Bool,
        apply: @escaping (TimeTrackerStore, Bool) throws -> Void
    ) {
        let actionName = AppStrings.localized(isCompleted ? "task.action.complete" : "task.action.reopen")
        Self.performCompletionWithUndo(
            isCompleted: isCompleted,
            actionName: actionName,
            in: context,
            apply: apply
        )
    }

    @discardableResult
    private static func performCompletionWithUndo(
        isCompleted: Bool,
        actionName: String,
        in context: SceneContext,
        apply: @escaping (TimeTrackerStore, Bool) throws -> Void
    ) -> Bool {
        guard context.feedbackRouter.perform({ try apply(context.store, isCompleted) }) != nil else { return false }
        context.undoManager?.record(name: actionName, owner: context.store) {
            Self.performCompletionWithUndo(
                isCompleted: !isCompleted,
                actionName: actionName,
                in: context,
                apply: apply
            )
        }
        return true
    }

    func presentFieldAlert(
        title: String, message: String?, text: String, placeholder: String, clearTitle: String?,
        keyboard: UIKeyboardType, onSave: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.keyboardType = keyboard
            field.clearButtonMode = .whileEditing
            if keyboard == .default { field.autocapitalizationType = .sentences }
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        if let clearTitle {
            alert.addAction(UIAlertAction(title: clearTitle, style: .destructive) { _ in onSave(nil) })
        }
        alert.addAction(UIAlertAction(title: AppStrings.done, style: .default) { _ in
            onSave(alert.textFields?.first?.text)
        })
        present(alert, animated: true)
    }

    // MARK: - Document Section

    func documentSection() -> ListSection {
        if !isDirty { adopt() }
        let isBlank = isBlankPlaceholder
        let depths = lines.depths()
        let chipsRevision = showsAttributeChipsForEditingTask ? store.taskReadModelRevision : 0
        let rows = lines.map { line -> ListRow in
            let depth = depths[line.id] ?? 0
            let menu = isBlank ? [] : actions(for: line)
            let trailing = isBlank ? [] : trailingSwipeActions(for: line)
            let swaps = line.task?.isNext == true && line.task?.runningSince == nil ? swapOptions(excluding: line.id) : []
            let showChips = showsAttributeChipsForEditingTask
                && editingLine == line.id
                && line.kind == .task
                && line.taskID != nil
                && !line.isBlank
            var row = ListRow(
                id: Self.rowPrefix + line.id.uuidString,
                content: RowContent(
                    line: line,
                    depth: depth,
                    showPlaceholder: isBlank,
                    showChips: showChips,
                    chipsRevision: showChips ? chipsRevision : 0,
                    trailingTitles: trailing.map(\.title),
                    menuTitles: menu.map(\.title),
                    swapTitles: swaps.map(\.title)
                ),
                configuration: { [weak self] state in
                    ViewConfiguration<PageLineView>(insets: Self.insets(for: line)) { view in
                        guard let self else { return }
                        // The cell also asks again between two reloads, when more has been typed.
                        let current = self.lines.first { $0.id == line.id } ?? line
                        let currentDepth = self.lines.depth(of: current.id)
                        let chips = (self.showsAttributeChipsForEditingTask && self.editingLine == current.id)
                            ? self.attributeChips(for: current)
                            : nil
                        view.configure(
                            line: current,
                            depth: currentDepth,
                            showPlaceholder: isBlank,
                            swapOptions: swaps,
                            attributeChips: chips,
                            isSelecting: state.isEditing,
                            editor: self
                        )
                    }
                },
                identifier: "page.line.\(line.id.uuidString)"
            )
            if line.task?.isNext == true {
                row.background = { _ in
                    var bg = UIBackgroundConfiguration.clear()
                    bg.backgroundColor = .secondarySystemBackground
                    bg.cornerRadius = 16
                    bg.backgroundInsets = .init(top: 6, leading: 16, bottom: 6, trailing: 16)
                    return bg
                }
            }
            row.menu = menu
            row.trailingSwipe = trailing
            if supportsMultiSelect, line.kind == .task, line.taskID != nil, !line.isBlank {
                row.isSelectableInEditingMode = true
                row.editingAccessibilityLabel = line.text
            }
            return row
        }
        var section = ListSection(id: Self.documentSectionID, rows: rows, appearance: .plain, onReorder: isBlank ? nil : { [weak self] rowIDs in
            guard let self else { return }
            let moved = draggingLineID
            draggingLineID = nil
            commit { $0.reordered(rowIDs.compactMap(Self.lineID(from:)), movedID: moved) }
        })
        section.verticalInsets = documentVerticalInsets
        return section
    }

    override func willDragRow(_ rowID: String) {
        draggingLineID = Self.lineID(from: rowID)
    }

    // MARK: - Three Core Functions & Undo

    @discardableResult
    func settle() -> Bool {
        pendingSave?.cancel(); pendingSave = nil
        let cleaned = lines.cleaningEmptyDrafts(keeping: editingLine)
        let hasGarbage = cleaned.map(\.id) != lines.map(\.id)
        let hasPendingTask = cleaned.contains {
            $0.kind == .task && $0.id != editingLine && (($0.taskID == nil && !$0.isBlank) || ($0.isStep && $0.isBlank))
        }
        guard isDirty || hasGarbage || hasPendingTask else { return true }
        if !isDirty, saved.isEmpty, cleaned.isEmpty { adopt(); reload(); return true }
        guard let created = save(from: saved, to: cleaned, editing: editingLine, discarding: []) else { return false }
        isDirty = false
        adopt()
        remember(created)
        reload()
        // A line that just became a task has attributes now.
        if created.isEmpty == false, let editingLine {
            DispatchQueue.main.async { [weak self] in
                if self?.editingLine == editingLine { self?.revealLine(editingLine) }
            }
        }
        return true
    }

    private func remember(_ created: Set<UUID>) {
        for line in lines { if let taskID = line.taskID, created.contains(taskID) { createdTasks[line.id] = taskID } }
    }

    func adopt() {
        saved = storedLines()
        var next = saved
        if let id = editingLine, let current = lines.first(where: { $0.id == id }) {
            if let idx = next.firstIndex(where: { $0.id == id }) {
                next[idx].text = current.text
                next[idx].isStep = current.isStep
            } else {
                // Preserve the visual slot of an unsaved in-memory draft (e.g., an empty task inserted mid-list).
                let oldIndex = lines.firstIndex(where: { $0.id == id }) ?? lines.count
                let anchorID = lines[0 ..< oldIndex].last(where: { candidate in
                    next.contains(where: { $0.id == candidate.id })
                })?.id
                if let anchorID, let anchorIdx = next.firstIndex(where: { $0.id == anchorID }) {
                    next.insert(current, at: anchorIdx + 1)
                } else {
                    next.insert(current, at: 0)
                }
            }
        }
        if next.isEmpty {
            let keepID = lines.count == 1 && lines[0].kind == .text && lines[0].isEmptyDraft ? lines[0].id : UUID()
            next = [PageEditorLine(id: keepID, kind: .text, text: "", sortOrder: 10)]
        }
        lines = next
    }

    func edit(_ new: [PageEditorLine], focus: (id: UUID, offset: Int)?, discarding: Set<UUID> = []) {
        // The list may not drop the row that has the keyboard: it would show other rows twice.
        if focus == nil { view.endEditing(true) }
        pendingSave?.cancel(); pendingSave = nil
        let before = lines
        recordUndo { $0.restore(before, from: new) }
        for line in before where line.taskID != nil { formerTasks[line.id] = line }

        lines = new; editingLine = focus?.id; typingLine = nil; isDirty = true
        let cleaned = lines.cleaningEmptyDrafts(keeping: editingLine)
        if let created = save(from: saved, to: cleaned, editing: editingLine, discarding: discarding) {
            isDirty = false
            adopt()
            remember(created)
        }

        if let focus, let existing = textView(for: focus.id), !existing.isFirstResponder { existing.becomeFirstResponder() }
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        if let focus { focusLine(focus.id, offset: focus.offset) }
        updateToolbarKind()
    }

    /// Another line than the one with the caret may change, so the caret stays.
    func commit(_ transform: ([PageEditorLine]) -> [PageEditorLine]) {
        let next = transform(lines)
        if next != lines { edit(next, focus: caret(in: next)) }
    }

    private func caret(in target: [PageEditorLine]) -> (id: UUID, offset: Int)? {
        guard let id = editingLine, let line = target.first(where: { $0.id == id }) else { return nil }
        let end = (line.text as NSString).length
        return (id, min(textView(for: id)?.selectedRange.location ?? end, end))
    }

    /// Taking back a new line leaves the caret at the end of the line above it.
    private func caretBeforeRemovedLine(in target: [PageEditorLine]) -> (id: UUID, offset: Int)? {
        guard let index = lines.firstIndex(where: { $0.id == editingLine }) else { return nil }
        let kept = Set(target.map(\.id))
        guard let id = lines[..<index].last(where: { kept.contains($0.id) })?.id ?? target.first?.id,
              let line = target.first(where: { $0.id == id }) else { return nil }
        return (id, (line.text as NSString).length)
    }

    func recordUndo(name: String? = nil, _ action: @escaping (PageEditorViewController) -> Void) {
        context.undoManager?.record(name: name, owner: self) { [weak self] in
            guard let self else { return false }
            action(self)
            return true
        }
    }

    func prepareForPageSwitch() {
        view.endEditing(true); editingLine = nil; typingLine = nil
        settle()
        pendingSave?.cancel(); pendingSave = nil
        lines = []; saved = []; isDirty = false; createdTasks = [:]; formerTasks = [:]
        // Clear only this page's body edits; other actions remain in window history.
        context.undoManager?.removeAllActions(withTarget: self)
    }

    func focusFirstBodyLine() {
        if lines.isEmpty { adopt() }
        guard let first = lines.first else { return }
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(first.id, offset: 0)
        updateToolbarKind()
    }

    private func restore(_ before: [PageEditorLine], from after: [PageEditorLine]) {
        pendingSave?.cancel(); pendingSave = nil
        let currentByID = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let target = lines.takingBack(from: after, to: before).map { line -> PageEditorLine in
            guard line.kind == .task, line.taskID == nil, !line.isBlank,
                  let taskID = currentByID[line.id]?.taskID, createdTasks[line.id] == taskID
            else { return line }
            var reused = line; reused.taskID = taskID; return reused
        }
        let kept = Set(target.compactMap(\.taskID))
        // Only undo takes back making the task; redo may just take its line off the page again.
        let discarding = context.undoManager?.isUndoing == true
            ? Set(lines.compactMap { line in line.taskID.flatMap { createdTasks[line.id] == $0 ? $0 : nil } }).subtracting(kept) : []
        edit(target, focus: caret(in: target), discarding: discarding)
    }

    // MARK: - Text, Toolbar & Drag Callbacks

    func didBeginEditing(_ id: UUID) {
        let changed = editingLine != id
        editingLine = id
        typingLine = nil
        updateToolbarKind()
        if showsAttributeChipsForEditingTask, changed { reload() }
        // Wait one runloop turn so the text view finishes placing its caret and the
        // keyboard layout guide updates the list bounds before revealing the caret.
        DispatchQueue.main.async { [weak self] in
            self?.revealLine(id)
        }
    }

    func didChangeText(_ text: String, for id: UUID) {
        guard let idx = lines.firstIndex(where: { $0.id == id }) else { return }
        if typingLine != id {
            let before = lines
            var after = lines
            after[idx].text = text
            recordUndo { $0.restore(before, from: after) }
            typingLine = id
        }
        lines[idx].text = text
        isDirty = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { self?.settle() }
        }
    }

    func didEndEditing(_ id: UUID) {
        let wasEditing = editingLine == id
        if wasEditing { editingLine = nil }
        typingLine = nil
        if showsAttributeChipsForEditingTask, wasEditing { reload() }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in self?.settle() }
    }

    func didReturn(on id: UUID, range: NSRange) { if let r = lines.splitting(lineID: id, replacing: range) { edit(r.lines, focus: r.focus) } }
    func didPaste(_ parts: [String], into id: UUID, range: NSRange) { if let r = lines.pasting(parts: parts, into: id, replacing: range) { edit(r.lines, focus: r.focus) } }

    func didBackspaceAtStart(on id: UUID) {
        guard let line = lines.first(where: { $0.id == id }) else { return }
        // Outdenting a nested task does not delete or convert it; only converting a top-level task to text checks protection.
        if line.kind == .task, line.parentID == nil, !canConvertOrRemoveLine(line) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return
        }
        if let r = lines.mergingUp(lineID: id) { edit(r.lines, focus: r.focus) }
    }

    func didIndent(_ id: UUID) {
        guard supportsIndentation, let next = lines.indenting(lineID: id) else { return }
        edit(next, focus: caret(in: next))
    }

    func didOutdent(_ id: UUID) {
        guard supportsIndentation, let next = lines.outdenting(lineID: id) else { return }
        edit(next, focus: caret(in: next))
    }

    func performOnLine(_ id: UUID, _ action: (PageEditorViewController, PageEditorLine) -> Void) {
        view.endEditing(true); editingLine = nil; settle()
        if let line = lines.first(where: { $0.id == id }) { action(self, line) }
    }

    func swapNext(currentID: UUID, with candidateID: UUID) {
        commit { $0.moving(lineID: candidateID, before: currentID) }
        scrollToRow(Self.rowPrefix + candidateID.uuidString, at: .centeredVertically, animated: true)
    }

    func menuElements(for id: UUID) -> [UIMenuElement] {
        guard let line = lines.first(where: { $0.id == id }) else { return [] }
        return RowAction.menu(actions(for: line))?.children ?? []
    }

    override func willChangeMultiSelecting(_ isMultiSelecting: Bool) {
        guard isMultiSelecting else { return }
        let hadEditingLine = editingLine != nil
        view.endEditing(true)
        editingLine = nil
        settle()
        if hadEditingLine { reload() }
    }

    @objc private func handleTapOnBlank(_ gesture: UITapGestureRecognizer) {
        guard isMultiSelecting == false else { return }
        let point = gesture.location(in: collectionView)
        guard let docSection = documentSectionIndex() else { return }
        if docSection > 0, let first = lines.first,
           let firstFrame = cell(forRow: Self.rowPrefix + first.id.uuidString)?.frame,
           point.y < firstFrame.minY
        {
            // Ignore blank taps inside an earlier section (such as the project header).
            return
        }
        if docSection == 0, let first = lines.first,
           let firstFrame = cell(forRow: Self.rowPrefix + first.id.uuidString)?.frame,
           point.y < firstFrame.minY
        {
            focusLine(first.id, offset: 0)
            return
        }
        if isInLaterSection(point, after: docSection) { return }
        if let last = lines.last, last.isEmptyDraft { focusLine(last.id, offset: 0); return }
        if isDirty { settle() }
        let (next, id) = lines.appendingEmptyTextLine()
        lines = next; editingLine = id
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(id, offset: 0); updateToolbarKind()
    }

    private func documentSectionIndex() -> Int? {
        guard let first = lines.first,
              let cell = cell(forRow: Self.rowPrefix + first.id.uuidString),
              let indexPath = collectionView.indexPath(for: cell)
        else { return collectionView.numberOfSections > 0 ? 0 : nil }
        return indexPath.section
    }

    /// A tap that just misses something below the document is not meant for it.
    private func isInLaterSection(_ point: CGPoint, after docSection: Int) -> Bool {
        let nextSection = docSection + 1
        guard collectionView.numberOfSections > nextSection else { return false }
        let headerY = collectionView.layoutAttributesForSupplementaryElement(
            ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: nextSection)
        )?.frame.minY
        let firstCellY: CGFloat? = collectionView.numberOfItems(inSection: nextSection) > 0
            ? collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: nextSection))?.frame.minY
            : nil
        guard let minY = [headerY, firstCellY].compactMap(\.self).min() else { return false }
        // A little above it still aims at the header.
        return (minY - 32 ... max(minY, collectionView.contentSize.height)).contains(point.y)
    }

    private func didSelectKindSegment() {
        let kinds: [PageLineKind] = [.text, .heading, .task]
        guard let id = editingLine, kinds.indices.contains(kindControl.selectedSegmentIndex) else { return }
        let chosen = kinds[kindControl.selectedSegmentIndex]
        if let current = lines.first(where: { $0.id == id }), current.kind == .task, chosen != .task,
           !canConvertOrRemoveLine(current)
        {
            updateToolbarKind()
            context.feedbackRouter.present(ProjectPageMutationError.cannotRemoveTaskWithContent)
            return
        }
        var next = lines.settingKind(chosen, for: id)
        if let index = next.firstIndex(where: { $0.id == id }), next[index].kind == .task, next[index].taskID == nil,
           let former = formerTasks[id]
        {
            next[index].taskID = former.taskID
            next[index].isStep = former.isStep
        }
        if next != lines { edit(next, focus: (id, textView(for: id)?.selectedRange.location ?? 0)) }
    }

    @objc private func runSecondaryToolbarAction() {
        if let handler = secondaryToolbarHandler {
            handler()
        } else {
            insertExistingTask()
        }
    }

    private func insertExistingTask() {
        let anchorID = editingLine
        // A closing sheet gives the caret back to the line that had it, not to the new one.
        view.endEditing(true); settle()
        pickExistingTask { [weak self] taskID, title in
            guard let self else { return }
            if let existing = lines.first(where: { $0.taskID == taskID }) {
                scrollToRow(Self.rowPrefix + existing.id.uuidString, at: .centeredVertically, animated: true)
                return
            }
            let next = lines.insertingTask(taskID: taskID, title: title, replacingOrAfter: anchorID)
            let focus: (UUID, Int)? = anchorID == nil ? nil
                : next.first(where: { $0.taskID == taskID }).map { ($0.id, ($0.text as NSString).length) }
            edit(next, focus: focus)
        }
    }

    /// Puts the caret back where it is now, for when the page moves to another shell.
    func caretKeeper() -> (() -> Void)? {
        caret(in: lines).map { caret in { [weak self] in self?.focusLine(caret.id, offset: caret.offset) } }
    }

    private func focusLine(_ id: UUID, offset: Int) {
        let rowID = Self.rowPrefix + id.uuidString
        // A row that grew may have pushed this one out of sight. The list then hides its cell, which cannot take the caret.
        collectionView.layoutIfNeeded()
        if cell(forRow: rowID)?.isHidden != false {
            scrollToRow(rowID, at: .bottom, animated: false)
            collectionView.layoutIfNeeded()
        }
        guard let view = textView(for: id) else { return }
        if !view.isFirstResponder { view.becomeFirstResponder() }
        view.setCaret(utf16Offset: offset)
        revealLine(id)
    }

    /// Keeps the caret clear of the bars, and the attributes below the text with it.
    private func revealLine(_ id: UUID) {
        updatePropertiesIfNeeded()
        collectionView.layoutIfNeeded()
        if showsAttributeChipsForEditingTask, let cell = cell(forRow: Self.rowPrefix + id.uuidString) {
            collectionView.scrollRectToVisible(cell.frame.insetBy(dx: 0, dy: -8), animated: false)
        }
        textView(for: id)?.revealCaret()
    }

    private func textView(for id: UUID) -> PageTextView? {
        cell(forRow: Self.rowPrefix + id.uuidString)?.firstDescendant(PageLineView.self)?.textView
    }

    private func updateToolbarKind() {
        guard let id = editingLine, let line = lines.first(where: { $0.id == id }) else {
            if supportsIndentation {
                outdentToolbarItem.isEnabled = false
                indentToolbarItem.isEnabled = false
            }
            return
        }
        let idx = switch line.kind { case .text: 0; case .heading: 1; case .task: 2 }
        if kindControl.selectedSegmentIndex != idx { kindControl.selectedSegmentIndex = idx }
        if supportsIndentation {
            outdentToolbarItem.isEnabled = lines.canOutdent(lineID: id)
            indentToolbarItem.isEnabled = lines.canIndent(lineID: id)
        } else if let action = toolbarAction(for: line) {
            secondaryToolbarItem.title = action.title
            secondaryToolbarItem.accessibilityIdentifier = "page.toolbar.lineAction"
            secondaryToolbarHandler = action.handler
        } else {
            secondaryToolbarItem.title = AppStrings.localized("page.toolbar.existingTask")
            secondaryToolbarItem.accessibilityIdentifier = "page.toolbar.existingTask"
            secondaryToolbarHandler = nil
        }
    }

    private func swapOptions(excluding lineID: UUID) -> [(id: UUID, title: String)] {
        lines.compactMap { $0.id != lineID && $0.kind == .task && $0.taskID != nil && $0.task?.isCompleted == false ? ($0.id, $0.text) : nil }
    }

    nonisolated static func rowID(for lineID: UUID) -> String {
        rowPrefix + lineID.uuidString
    }

    nonisolated static func lineID(from rowID: String) -> UUID? {
        rowID.hasPrefix(rowPrefix) ? UUID(uuidString: String(rowID.dropFirst(rowPrefix.count))) : nil
    }

    private static func insets(for line: PageEditorLine) -> NSDirectionalEdgeInsets {
        switch line.kind {
        case .heading, .text: .init(top: 0, leading: 16, bottom: 0, trailing: 16)
        case .task: line.task?.isNext == true ? .init(top: 18, leading: 28, bottom: 18, trailing: 28) : .init(top: 0, leading: 12, bottom: 0, trailing: 12)
        }
    }
}
