import UIKit

/// Inline document editor built on `ListViewController`.
/// Holds one `lines` array in memory and routes every edit through `settle()`, `adopt()`, and `edit(_:focus:)`.
class PageEditorViewController: ListViewController, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    private static let documentSectionID = "page.document"
    private nonisolated static let rowPrefix = "page.line."

    private struct RowContent: Hashable {
        let line: PageEditorLine
        let showPlaceholder: Bool
        let menuTitles: [String]
        let swapTitles: [String]
    }

    private(set) var lines: [PageEditorLine] = []
    private var saved: [PageEditorLine] = []
    private var isDirty = false
    private var editingLine: UUID?
    private var pendingSave: Task<Void, Never>?
    private var typingLine: UUID?
    private var createdTaskIDs: Set<UUID> = []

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

    private(set) lazy var accessoryToolbar: UIToolbar = {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 48))
        bar.autoresizingMask = .flexibleWidth
        let insertTask = UIBarButtonItem(title: AppStrings.localized("page.toolbar.existingTask"), primaryAction: UIAction { [weak self] _ in self?.insertExistingTask() })
        insertTask.accessibilityIdentifier = "page.toolbar.existingTask"
        let dismiss = UIBarButtonItem(image: UIImage(systemName: "keyboard.chevron.compact.down"), primaryAction: UIAction { [weak self] _ in self?.view.endEditing(true) })
        dismiss.accessibilityLabel = AppStrings.localized("page.toolbar.dismissKeyboard")
        bar.items = [UIBarButtonItem(customView: kindControl), insertTask, .flexibleSpace(), dismiss]
        bar.sizeToFit()
        return bar
    }()

    override var undoManager: UndoManager? { pageUndoManager }
    override var canBecomeFirstResponder: Bool { true }
    private var isBlankPlaceholder: Bool { saved.isEmpty && lines.count == 1 && lines[0].isEmptyDraft }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        collectionView.dragInteractionEnabled = true
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        let blankView = UIView()
        blankView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTapOnBlank)))
        collectionView.backgroundView = blankView
        NotificationCenter.default.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); settle() }
    @objc private func handleWillResignActive() { settle() }

    // MARK: - Subclass Hooks

    func storedLines() -> [PageEditorLine] { [] }
    @discardableResult func save(from _: [PageEditorLine], to _: [PageEditorLine], editing _: UUID?, discarding _: Set<UUID>) -> Set<UUID>? { [] }
    func actions(for _: PageEditorLine) -> [RowAction] { [] }
    func trailingSwipeActions(for _: PageEditorLine) -> [RowAction] { [] }
    func toggleCompletion(_: PageEditorLine) {}
    func toggleTimer(_: PageEditorLine) {}
    func pickExistingTask(then _: @escaping (UUID, String) -> Void) {}

    // MARK: - Document Section

    func documentSection() -> ListSection {
        if !isDirty { adopt() }
        let isBlank = isBlankPlaceholder
        let rows = lines.map { line -> ListRow in
            let menu = isBlank ? [] : actions(for: line)
            let swaps = line.task?.isNext == true ? swapOptions(excluding: line.id) : []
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
        return ListSection(id: Self.documentSectionID, rows: rows, appearance: .plain)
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
        createdTaskIDs.formUnion(created)
        adopt()
        reload()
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
        pendingSave?.cancel(); pendingSave = nil
        let before = lines
        recordUndo { $0.restore(before) }

        lines = new; editingLine = focus?.id; typingLine = nil; isDirty = true
        let cleaned = lines.cleaningEmptyDrafts(keeping: editingLine)
        if let created = save(from: saved, to: cleaned, editing: editingLine, discarding: discarding) {
            isDirty = false
            createdTaskIDs.formUnion(created)
            adopt()
        }

        if let focus, let existing = textView(for: focus.id), !existing.isFirstResponder { existing.becomeFirstResponder() }
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        if let focus { focusLine(focus.id, offset: focus.offset) }
        updateToolbarKind()
    }

    func commit(_ transform: ([PageEditorLine]) -> [PageEditorLine]) { edit(transform(lines), focus: nil) }

    func recordUndo(_ action: @escaping (PageEditorViewController) -> Void) {
        pageUndoManager.enableUndoRegistration()
        pageUndoManager.beginUndoGrouping()
        pageUndoManager.registerUndo(withTarget: self, handler: action)
        pageUndoManager.endUndoGrouping()
        pageUndoManager.disableUndoRegistration()
    }

    func prepareForPageSwitch() {
        view.endEditing(true); editingLine = nil; typingLine = nil
        settle()
        pendingSave?.cancel(); pendingSave = nil
        lines = []; saved = []; isDirty = false; createdTaskIDs = []
        pageUndoManager.removeAllActions()
    }

    private func restore(_ rawTarget: [PageEditorLine]) {
        pendingSave?.cancel(); pendingSave = nil
        let currentByID = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let target = rawTarget.map { line -> PageEditorLine in
            guard line.kind == .task, line.taskID == nil, !line.isBlank,
                  let taskID = currentByID[line.id]?.taskID, createdTaskIDs.contains(taskID)
            else { return line }
            var reused = line; reused.taskID = taskID; return reused
        }
        let kept = Set(target.compactMap(\.taskID))
        let discarding = Set(lines.compactMap(\.taskID)).intersection(createdTaskIDs).subtracting(kept)
        let focus: (id: UUID, offset: Int)? = editingLine.flatMap { id in
            guard let line = target.first(where: { $0.id == id }) else { return nil }
            let offset = textView(for: id)?.selectedRange.location ?? (line.text as NSString).length
            return (id, min(offset, (line.text as NSString).length))
        }
        edit(target, focus: focus, discarding: discarding)
    }

    // MARK: - Text, Toolbar & Drag Callbacks

    func didBeginEditing(_ id: UUID) { editingLine = id; typingLine = nil; updateToolbarKind() }

    func didChangeText(_ text: String, for id: UUID) {
        guard let idx = lines.firstIndex(where: { $0.id == id }) else { return }
        if typingLine != id {
            let before = lines
            recordUndo { $0.restore(before) }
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

    @objc private func handleTapOnBlank() {
        if let last = lines.last, last.isEmptyDraft { focusLine(last.id, offset: 0); return }
        if isDirty { settle() }
        let (next, id) = lines.appendingEmptyTextLine()
        lines = next; editingLine = id
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(id, offset: 0); updateToolbarKind()
    }

    private func didSelectKindSegment() {
        let kinds: [PageLineKind] = [.text, .heading, .task]
        guard let id = editingLine, kinds.indices.contains(kindControl.selectedSegmentIndex) else { return }
        let next = lines.settingKind(kinds[kindControl.selectedSegmentIndex], for: id)
        if next != lines { edit(next, focus: (id, textView(for: id)?.selectedRange.location ?? 0)) }
    }

    private func insertExistingTask() {
        let anchorID = editingLine; settle()
        pickExistingTask { [weak self] taskID, title in
            self?.commit { $0.insertingTask(taskID: taskID, title: title, replacingOrAfter: anchorID) }
        }
    }

    func collectionView(_: UICollectionView, itemsForBeginning _: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard !isBlankPlaceholder, sectionIdentifier(for: indexPath.section) == Self.documentSectionID,
              let id = itemIdentifier(at: indexPath).flatMap(Self.lineID(from:)), editingLine != id
        else { return [] }
        settle()
        let item = UIDragItem(itemProvider: NSItemProvider(object: id.uuidString as NSString))
        item.localObject = id
        return [item]
    }

    func collectionView(_: UICollectionView, canHandle session: any UIDropSession) -> Bool { session.localDragSession != nil }

    func collectionView(_: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath dest: IndexPath?) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil, let dest, sectionIdentifier(for: dest.section) == Self.documentSectionID
        else { return .init(operation: .forbidden) }
        return .init(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let draggedID = coordinator.items.first?.dragItem.localObject as? UUID,
              let dest = coordinator.destinationIndexPath, sectionIdentifier(for: dest.section) == Self.documentSectionID
        else { return }
        commit { $0.moving(lineID: draggedID, toIndex: dest.item) }
    }

    private func focusLine(_ id: UUID, offset: Int) {
        let rowID = Self.rowPrefix + id.uuidString
        if cell(forRow: rowID) == nil { scrollToRow(rowID, at: .bottom, animated: false); collectionView.layoutIfNeeded() }
        guard let view = textView(for: id) else { return }
        if !view.isFirstResponder { view.becomeFirstResponder() }
        view.setCaret(utf16Offset: offset)
    }

    private func textView(for id: UUID) -> PageTextView? {
        cell(forRow: Self.rowPrefix + id.uuidString)?.firstDescendant(PageLineView.self)?.textView
    }

    private func updateToolbarKind() {
        guard let id = editingLine, let line = lines.first(where: { $0.id == id }) else { return }
        let idx = switch line.kind { case .text: 0; case .heading: 1; case .task: 2 }
        if kindControl.selectedSegmentIndex != idx { kindControl.selectedSegmentIndex = idx }
    }

    private func swapOptions(excluding lineID: UUID) -> [(id: UUID, title: String)] {
        lines.compactMap { $0.id != lineID && $0.kind == .task && $0.taskID != nil && $0.task?.isCompleted == false ? ($0.id, $0.text) : nil }
    }

    private nonisolated static func lineID(from rowID: String) -> UUID? {
        rowID.hasPrefix(rowPrefix) ? UUID(uuidString: String(rowID.dropFirst(rowPrefix.count))) : nil
    }

    private static func insets(for line: PageEditorLine) -> NSDirectionalEdgeInsets {
        switch line.kind {
        case .heading: .init(top: 14, leading: 16, bottom: 4, trailing: 16)
        case .text: .init(top: 5, leading: 16, bottom: 5, trailing: 16)
        case .task: line.task?.isNext == true ? .init(top: 18, leading: 28, bottom: 18, trailing: 28) : .init(top: 4, leading: 12, bottom: 4, trailing: 12)
        }
    }
}
