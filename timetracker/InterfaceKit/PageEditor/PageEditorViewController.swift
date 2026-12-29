import UIKit

/// Inline document editor built on `ListViewController`.
/// Holds one `lines` array in memory and routes every edit through `settle()`, `adopt()`, and `edit(_:focus:)`.
class PageEditorViewController: ListViewController {
    private static let documentSectionID = "page.document"
    private nonisolated static let rowPrefix = "page.line."

    private struct RowContent: Hashable {
        let line: PageEditorLine
        let showPlaceholder: Bool
        let menuTitles: [String]
        let swapTitles: [String]
    }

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
    /// The task each line was turned into here. Taking that back takes the task away too.
    private var createdTasks: [UUID: UUID] = [:]
    /// What lines turned into text were, so that turning one back does not create a second task.
    private var formerTasks: [UUID: PageEditorLine] = [:]

    /// Undo registration stays disabled except inside `recordUndo(_:)` so UIKit's
    /// built-in UITextView typing undo cannot register into this manager.
    private let pageUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.disableUndoRegistration()
        return manager
    }()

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

    private lazy var editingToolbar: UIToolbar = {
        let bar = UIToolbar()
        let dismiss = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction: UIAction { [weak self] _ in self?.view.endEditing(true) })
        dismiss.accessibilityLabel = AppStrings.localized("page.toolbar.dismissKeyboard")
        let kind = UIBarButtonItem(customView: kindControl)
        kind.hidesSharedBackground = true
        bar.items = [kind, secondaryToolbarItem, .flexibleSpace(), dismiss]
        return bar
    }()

    override var undoManager: UndoManager? { pageUndoManager }
    /// The page takes undo while no line has the caret. Without its own input view a menu would bring the keyboard up.
    override var canBecomeFirstResponder: Bool { true }
    override var inputView: UIView? { noInputView }
    /// A closing sheet asks for this; the caret stays in the line that has it.
    @discardableResult
    override func becomeFirstResponder() -> Bool {
        editingLine.flatMap(textView(for:))?.becomeFirstResponder() ?? super.becomeFirstResponder()
    }

    private let noInputView = UIView()
    private var isBlankPlaceholder: Bool { saved.isEmpty && lines.count == 1 && lines[0].isEmptyDraft }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        liftsRows = true
        let blankView = UIView()
        blankView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTapOnBlank(_:))))
        collectionView.backgroundView = blankView
        NotificationCenter.default.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    /// The app may have been stopped with the caret still in a new task.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        settle()
    }

    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); settle() }
    @objc private func handleWillResignActive() { settle() }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isEditing = editingLine != nil
        guard isEditing != (bottomBar === editingToolbar) else { return }
        bottomBar = isEditing ? editingToolbar : nil
        onEditingChange?(isEditing)
        // The bar takes room from the list.
        if let editingLine { DispatchQueue.main.async { [weak self] in self?.textView(for: editingLine)?.revealCaret() } }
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

    func storedLines() -> [PageEditorLine] { [] }
    @discardableResult func save(from _: [PageEditorLine], to _: [PageEditorLine], editing _: UUID?, discarding _: Set<UUID>) -> Set<UUID>? { [] }
    func actions(for _: PageEditorLine) -> [RowAction] { [] }
    func toolbarAction(for _: PageEditorLine) -> RowAction? { nil }
    func trailingSwipeActions(for _: PageEditorLine) -> [RowAction] { [] }
    func toggleCompletion(_: PageEditorLine) {}
    func toggleTimer(_: PageEditorLine) {}
    func startTimerAlongside(_: PageEditorLine) {}
    func pickExistingTask(then _: @escaping (UUID, String) -> Void) {}

    // MARK: - Document Section

    func documentSection() -> ListSection {
        if !isDirty { adopt() }
        let isBlank = isBlankPlaceholder
        let rows = lines.map { line -> ListRow in
            let menu = isBlank ? [] : actions(for: line)
            let swaps = line.task?.isNext == true && line.task?.runningSince == nil ? swapOptions(excluding: line.id) : []
            var row = ListRow(
                id: Self.rowPrefix + line.id.uuidString,
                content: RowContent(line: line, showPlaceholder: isBlank, menuTitles: menu.map(\.title), swapTitles: swaps.map(\.title)),
                configuration: { [weak self] _ in
                    ViewConfiguration<PageLineView>(insets: Self.insets(for: line)) { view in
                        guard let self else { return }
                        // The cell also asks again between two reloads, when more has been typed.
                        let current = self.lines.first { $0.id == line.id } ?? line
                        view.configure(line: current, showPlaceholder: isBlank, swapOptions: swaps, editor: self)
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
            row.trailingSwipe = isBlank ? [] : trailingSwipeActions(for: line)
            return row
        }
        return ListSection(id: Self.documentSectionID, rows: rows, appearance: .plain, onReorder: isBlank ? nil : { [weak self] rowIDs in
            self?.commit { $0.reordered(rowIDs.compactMap(Self.lineID(from:))) }
        })
    }

    // MARK: - Three Core Functions & Undo

    func settle() {
        pendingSave?.cancel(); pendingSave = nil
        let cleaned = lines.cleaningEmptyDrafts(keeping: editingLine)
        let hasGarbage = cleaned.map(\.id) != lines.map(\.id)
        let hasPendingTask = cleaned.contains {
            $0.kind == .task && $0.id != editingLine && (($0.taskID == nil && !$0.isBlank) || ($0.isStep && $0.isBlank))
        }
        guard isDirty || hasGarbage || hasPendingTask else { return }
        if !isDirty, saved.isEmpty, cleaned.isEmpty { adopt(); reload(); return }
        guard let created = save(from: saved, to: cleaned, editing: editingLine, discarding: []) else { return }
        isDirty = false
        adopt()
        remember(created)
        reload()
    }

    private func remember(_ created: Set<UUID>) {
        for line in lines { if let taskID = line.taskID, created.contains(taskID) { createdTasks[line.id] = taskID } }
    }

    private func adopt() {
        saved = storedLines()
        var next = saved
        if let id = editingLine, let current = lines.first(where: { $0.id == id }) {
            if let idx = next.firstIndex(where: { $0.id == id }) {
                next[idx].text = current.text
                next[idx].isStep = current.isStep
            } else {
                next.append(current)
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

    func recordUndo(_ action: @escaping (PageEditorViewController) -> Void) {
        pageUndoManager.enableUndoRegistration()
        pageUndoManager.beginUndoGrouping()
        pageUndoManager.registerUndo(withTarget: self, handler: action)
        pageUndoManager.endUndoGrouping()
        pageUndoManager.disableUndoRegistration()
        // A shake asks the first responder, and a row that went away or a menu leaves none.
        if editingLine == nil { DispatchQueue.main.async { [weak self] in self?.claimUndo() } }
    }

    private func claimUndo() {
        guard editingLine == nil, view.window?.rootViewController?.presentedViewController == nil else { return }
        becomeFirstResponder()
    }

    func prepareForPageSwitch() {
        view.endEditing(true); editingLine = nil; typingLine = nil
        settle()
        pendingSave?.cancel(); pendingSave = nil
        lines = []; saved = []; isDirty = false; createdTasks = [:]; formerTasks = [:]
        pageUndoManager.removeAllActions()
        // Removing all actions turned registration on again.
        pageUndoManager.disableUndoRegistration()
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
        let discarding = pageUndoManager.isUndoing
            ? Set(lines.compactMap { line in line.taskID.flatMap { createdTasks[line.id] == $0 ? $0 : nil } }).subtracting(kept) : []
        edit(target, focus: caret(in: target), discarding: discarding)
    }

    // MARK: - Text, Toolbar & Drag Callbacks

    func didBeginEditing(_ id: UUID) {
        editingLine = id
        typingLine = nil
        updateToolbarKind()
        // Wait one runloop turn so the text view finishes placing its caret and the
        // keyboard layout guide updates the list bounds before revealing the caret.
        DispatchQueue.main.async { [weak self] in
            self?.textView(for: id)?.revealCaret()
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
        if editingLine == id { editingLine = nil }
        typingLine = nil
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in self?.settle() }
    }

    func didReturn(on id: UUID, range: NSRange) { if let r = lines.splitting(lineID: id, replacing: range) { edit(r.lines, focus: r.focus) } }
    func didPaste(_ parts: [String], into id: UUID, range: NSRange) { if let r = lines.pasting(parts: parts, into: id, replacing: range) { edit(r.lines, focus: r.focus) } }
    func didBackspaceAtStart(on id: UUID) { if let r = lines.mergingUp(lineID: id) { edit(r.lines, focus: r.focus) } }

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

    @objc private func handleTapOnBlank(_ gesture: UITapGestureRecognizer) {
        if let first = lines.first,
           let firstFrame = cell(forRow: Self.rowPrefix + first.id.uuidString)?.frame,
           gesture.location(in: collectionView).y < firstFrame.minY
        {
            focusLine(first.id, offset: 0)
            return
        }
        if isInLaterSection(gesture.location(in: collectionView)) { return }
        if let last = lines.last, last.isEmptyDraft { focusLine(last.id, offset: 0); return }
        if isDirty { settle() }
        let (next, id) = lines.appendingEmptyTextLine()
        lines = next; editingLine = id
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(id, offset: 0); updateToolbarKind()
    }

    /// A tap that just misses something below the document is not meant for it.
    private func isInLaterSection(_ point: CGPoint) -> Bool {
        guard collectionView.numberOfSections > 1, let header = collectionView.layoutAttributesForSupplementaryElement(
            ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: 1)
        ) else { return false }
        // A little above it still aims at the header.
        return (header.frame.minY - 32 ... max(header.frame.minY, collectionView.contentSize.height)).contains(point.y)
    }

    private func didSelectKindSegment() {
        let kinds: [PageLineKind] = [.text, .heading, .task]
        guard let id = editingLine, kinds.indices.contains(kindControl.selectedSegmentIndex) else { return }
        var next = lines.settingKind(kinds[kindControl.selectedSegmentIndex], for: id)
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
        view.revealCaret()
    }

    private func textView(for id: UUID) -> PageTextView? {
        cell(forRow: Self.rowPrefix + id.uuidString)?.firstDescendant(PageLineView.self)?.textView
    }

    private func updateToolbarKind() {
        guard let id = editingLine, let line = lines.first(where: { $0.id == id }) else { return }
        let idx = switch line.kind { case .text: 0; case .heading: 1; case .task: 2 }
        if kindControl.selectedSegmentIndex != idx { kindControl.selectedSegmentIndex = idx }
        if let action = toolbarAction(for: line) {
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

    private nonisolated static func lineID(from rowID: String) -> UUID? {
        rowID.hasPrefix(rowPrefix) ? UUID(uuidString: String(rowID.dropFirst(rowPrefix.count))) : nil
    }

    private static func insets(for line: PageEditorLine) -> NSDirectionalEdgeInsets {
        switch line.kind {
        case .heading, .text: .init(top: 0, leading: 16, bottom: 0, trailing: 16)
        case .task: line.task?.isNext == true ? .init(top: 18, leading: 28, bottom: 18, trailing: 28) : .init(top: 0, leading: 12, bottom: 0, trailing: 12)
        }
    }
}
