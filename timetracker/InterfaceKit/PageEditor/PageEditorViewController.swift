import UIKit

/// Inline document editor built on `ListViewController`.
/// Holds one `lines` array in memory and routes every edit through `settle()`, `adopt()`, and `edit(_:focus:)`.
class PageEditorViewController: ListViewController {
    static let documentSectionID = "page.document"
    private nonisolated static let rowPrefix = "page.line."

    private struct RowContent: Hashable {
        let line: PageEditorLine
        let depth: Int
        let showPlaceholder: Bool
        let showChips: Bool
        let chipsRevision: UInt64
        let swipeTitles: [String]
        let menuTitles: [String]
        let swapTitles: [String]
    }

    let context: SceneContext
    var store: TimeTrackerStore { context.store }

    /// Tells that a line got the caret, or that none has it any more.
    var onEditingChange: ((Bool) -> Void)?

    private struct ViewportMetrics: Equatable {
        let boundsSize: CGSize
        let adjustedContentInset: UIEdgeInsets
        let contentSize: CGSize
    }

    private(set) var lines: [PageEditorLine] = []
    private var saved: [PageEditorLine] = []
    /// The lines of the page that do not show. An edit only changes their places.
    private var hidden: [PageEditorLine] = []
    private var isDirty = false
    private(set) var editingLine: UUID? {
        didSet {
            guard editingLine != oldValue else { return }
            if editingLine != nil { needsRevealEditingLine = true }
            viewIfLoaded?.setNeedsLayout()
        }
    }

    private var lastViewportMetrics: ViewportMetrics?
    private var needsRevealEditingLine = false
    private var contentSizeObservation: NSKeyValueObservation?

    /// What is typed into a line while it has the caret.
    private struct Typing {
        let lineID: UUID
        /// The line before all of it.
        let original: PageEditorLine?
        /// The last one goes on until there is a pause, or something is deleted after it was typed.
        var steps: [PageHistory.Step]
        var changedAt = Date()
        var isDeleting = false
        var isComposing = false
        var step: PageHistory.Step? { steps.last }
    }

    private var typing: Typing?
    /// A project makes a task while its first name is typed. These go again with that name.
    private var emptiedTasks: Set<UUID> = []
    /// What lines turned into text were, so that turning one back does not create a second task.
    private var formerTasks: [UUID: PageEditorLine] = [:]

    private lazy var kindControl: UISegmentedControl = {
        let control = UISegmentedControl(items: [
            AppStrings.localized("page.toolbar.text"),
            AppStrings.localized("page.toolbar.heading"),
            AppStrings.localized("page.toolbar.task"),
        ])
        control.selectedSegmentIndex = 0
        // As wide as its words, so that the rest of the bar fits in every language.
        control.apportionsSegmentWidthsByContent = true
        control.addAction(UIAction { [weak self] _ in self?.didSelectKindSegment() }, for: .valueChanged)
        return control
    }()

    private lazy var existingTaskToolbarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: AppStrings.localized("page.toolbar.existingTask"),
            style: .plain,
            target: self,
            action: #selector(insertExistingTask)
        )
        item.accessibilityIdentifier = "page.toolbar.existingTask"
        return item
    }()

    /// The title shows in the menu of what does not fit on the bar.
    private static func toolbarItem(_ titleKey: String, symbol: String, action: @escaping () -> Void) -> UIBarButtonItem {
        let title = AppStrings.localized(titleKey)
        let item = UIBarButtonItem(primaryAction: UIAction(title: title, image: UIImage(systemName: symbol)) { _ in action() })
        item.accessibilityLabel = title
        return item
    }

    private lazy var outdentToolbarItem: UIBarButtonItem = {
        let item = Self.toolbarItem("page.toolbar.outdent", symbol: "decrease.indent") { [weak self] in
            if let id = self?.editingLine { self?.didOutdent(id) }
        }
        item.accessibilityIdentifier = "page.toolbar.outdent"
        item.isEnabled = false
        return item
    }()

    private lazy var indentToolbarItem: UIBarButtonItem = {
        let item = Self.toolbarItem("page.toolbar.indent", symbol: "increase.indent") { [weak self] in
            if let id = self?.editingLine { self?.didIndent(id) }
        }
        item.accessibilityIdentifier = "page.toolbar.indent"
        item.isEnabled = false
        return item
    }()

    private lazy var editingToolbar: UIToolbar = {
        let bar = BottomToolbar()
        let dismiss = Self.toolbarItem("page.toolbar.dismissKeyboard", symbol: "keyboard.chevron.compact.down") { [weak self] in
            self?.finishEditing()
        }
        let kind = UIBarButtonItem(customView: kindControl)
        kind.hidesSharedBackground = true
        bar.items = supportsIndentation
            ? [kind, outdentToolbarItem, indentToolbarItem, .flexibleSpace(), dismiss]
            : [kind, existingTaskToolbarItem, .flexibleSpace(), dismiss]
        return bar
    }()

    /// A closing sheet asks for this; the caret stays in the line that has it.
    @discardableResult
    override func becomeFirstResponder() -> Bool {
        editingLine.flatMap(textView(for:))?.becomeFirstResponder() ?? super.becomeFirstResponder()
    }

    private var isBlankPlaceholder: Bool { lines.count == 1 && lines[0].isEmptyDraft }

    init(context: SceneContext, appearance: UICollectionLayoutListConfiguration.Appearance = .insetGrouped) {
        self.context = context
        super.init(appearance: appearance)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        context.pageHistory.add(self)
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        let blankView = UIView()
        blankView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTapOnBlank(_:))))
        collectionView.backgroundView = blankView
        contentSizeObservation = collectionView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            // The rows get their places only when this layout is done.
            MainActor.assumeIsolated { self?.view.setNeedsLayout() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        settle()
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func saveTyping() { settle() }

    /// A date or a timer the task gets meanwhile changes what the toolbar offers.
    override func updateProperties() {
        super.updateProperties()
        if editingLine != nil { updateToolbarKind() }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let isEditing = editingLine != nil
        // The formats are the one bar while writing, also with a keyboard of glass and keys.
        if isMultiSelecting == false, let tabs = tabBarController, tabs.isTabBarHidden != isEditing {
            // This is within a layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, isMultiSelecting == false, viewIfLoaded?.window != nil else { return }
                tabs.setTabBarHidden(editingLine != nil, animated: true)
            }
        }
        // On its side a phone has room for either a bar or a third line.
        let hidesNavigationBar = isEditing && traitCollection.verticalSizeClass == .compact
        if let navigation = navigationController, navigation.isNavigationBarHidden != hidesNavigationBar {
            DispatchQueue.main.async { [weak self] in
                guard self?.viewIfLoaded?.window != nil else { return }
                navigation.setNavigationBarHidden(hidesNavigationBar, animated: true)
            }
        }
        guard isEditing != (bottomBar === editingToolbar) else { return }
        bottomBar = isEditing ? editingToolbar : nil
        onEditingChange?(isEditing)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let id = editingLine { textView(for: id)?.writePending() }
        revealEditingLineIfNeeded()
    }

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        needsRevealEditingLine = false
    }

    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        super.scrollViewDidChangeAdjustedContentInset(scrollView)
        view.setNeedsLayout()
    }

    // MARK: - Subclass Hooks

    var page: PageTarget { fatalError("A page says what it shows") }
    var supportsIndentation: Bool { false }
    var showsChipsForEditingTask: Bool { false }
    var documentVerticalInsets: (top: CGFloat?, bottom: CGFloat?)? { nil }

    func storedLines() -> [PageEditorLine] { [] }
    func actions(for _: PageEditorLine) -> [RowAction] { [] }
    func leadingSwipeActions(for _: PageEditorLine) -> [RowAction] { [] }
    func trailingSwipeActions(for _: PageEditorLine) -> [RowAction] { [] }
    func canConvertOrRemoveLine(_: PageEditorLine) -> Bool { true }
    func chips(for _: PageEditorLine) -> PageLineChips? { nil }
    /// What a line carries to another view.
    func dragItem(for _: PageEditorLine) -> UIDragItem? { nil }
    func toggleCompletion(_: PageEditorLine) {}
    func openTask(_: PageEditorLine) {}
    func pickExistingTask(then _: @escaping (UUID, String) -> Void) {}

    /// The task the timer and the tick of a line act on.
    func workTask(of line: PageEditorLine) -> TaskNode? {
        line.taskID.flatMap(store.task(for:)).map { store.rowActionTarget(for: $0).actionTask }
    }

    func toggleTimer(_ line: PageEditorLine) {
        guard let task = workTask(of: line) else { return }
        context.toggleTimer(for: task.id, onItsDay: true)
    }

    // MARK: - Shared Helpers

    // MARK: - Document Section

    func documentSection() -> ListSection {
        if !isDirty { adopt() }
        let isBlank = isBlankPlaceholder
        let depths = lines.depths()
        let chipsRevision = showsChipsForEditingTask ? store.taskReadModelRevision : 0
        let rows = lines.map { line -> ListRow in
            let depth = depths[line.id] ?? 0
            let menu = isBlank ? [] : actions(for: line)
            let leading = isBlank ? [] : leadingSwipeActions(for: line)
            let trailing = isBlank ? [] : trailingSwipeActions(for: line)
            let swaps = line.task?.isNext == true && line.task?.runningSince == nil ? swapOptions(excluding: line.id) : []
            let showChips = showsChipsForEditingTask
                && editingLine == line.id
                && line.kind == .task
            var row = ListRow(
                id: Self.rowPrefix + line.id.uuidString,
                content: RowContent(
                    line: line,
                    depth: depth,
                    showPlaceholder: isBlank,
                    showChips: showChips,
                    chipsRevision: showChips ? chipsRevision : 0,
                    swipeTitles: (leading + trailing).map(\.title),
                    menuTitles: menu.map(\.title),
                    swapTitles: swaps.map(\.title)
                ),
                configuration: { [weak self] state in
                    ViewConfiguration<PageLineView>(insets: Self.insets(for: line), fillsWidth: true) { view in
                        guard let self else { return }
                        // The cell also asks again between two reloads, when more has been typed.
                        let current = self.lines.first { $0.id == line.id } ?? line
                        let currentDepth = self.lines.depth(of: current.id)
                        let chips = (self.showsChipsForEditingTask && self.editingLine == current.id)
                            ? self.chips(for: current)
                            : nil
                        view.configure(
                            line: current,
                            depth: currentDepth,
                            showPlaceholder: isBlank,
                            swapOptions: swaps,
                            chips: chips,
                            isSelecting: state.isEditing,
                            editor: self
                        )
                    }
                },
                identifier: "page.line.\(line.id.uuidString)"
            )
            if line.task?.isNext == true {
                // In line with the cards around the text.
                let margins = systemMinimumLayoutMargins
                row.background = { _ in
                    var bg = UIBackgroundConfiguration.clear()
                    bg.backgroundColor = .secondarySystemBackground
                    bg.cornerRadius = 16
                    bg.backgroundInsets = .init(top: 6, leading: margins.leading, bottom: 6, trailing: margins.trailing)
                    return bg
                }
            }
            row.menu = menu
            row.isReorderable = isBlank == false
            row.dragItem = { [weak self] in self?.dragItem(for: line) }
            row.leadingSwipe = leading
            row.trailingSwipe = trailing
            if supportsMultiSelect, line.kind == .task, line.taskID != nil, !line.isBlank {
                row.isSelectableInEditingMode = true
                row.editingAccessibilityLabel = line.text
            }
            return row
        }
        var section = ListSection(id: Self.documentSectionID, rows: rows, appearance: .plain, onReorder: { [weak self] rowIDs in
            guard let self, let rowID = movedRowID else { return }
            guard let moved = Self.lineID(from: rowID) else { return insertRow(rowID, in: rowIDs) }
            let next = moving(moved, in: rowIDs, sideways: movedSideways)
            guard next != lines else { return }
            edit(
                next, focus: caret(in: next), name: undoName("undo.task.moveFormat", line: moved),
                message: moveMessage(for: moved, in: next)
            )
        })
        section.verticalInsets = documentVerticalInsets
        return section
    }

    /// A row of another section was dropped among the lines.
    func insertRow(_: String, in _: [String]) {}

    private func moving(_ id: UUID, in rowIDs: [String], sideways: CGFloat) -> [PageEditorLine] {
        let levels = supportsIndentation ? Int(sideways / PageLineView.indentStep) : 0
        return lines.reordered(rowIDs.compactMap(Self.lineID(from:)), movedID: id, levels: levels)
    }

    override func dropParent(ofRow rowID: String, in rowIDs: [String], sideways: CGFloat) -> String? {
        guard let id = Self.lineID(from: rowID) else { return nil }
        return moving(id, in: rowIDs, sideways: sideways).first { $0.id == id }?.parentID.map(Self.rowID(for:))
    }

    private func moveMessage(for id: UUID, in next: [PageEditorLine]) -> String? {
        guard let index = next.firstIndex(where: { $0.id == id }) else { return nil }
        let line = next[index]
        if line.parentID != lines.first(where: { $0.id == id })?.parentID,
           let parent = next.first(where: { $0.id == line.parentID })
        {
            return String(format: AppStrings.localized("list.moved.intoFormat"), shortName(of: line), shortName(of: parent))
        }
        let above = next[..<index].last { $0.parentID == line.parentID && !$0.isBlank }
        return Self.movedMessage(shortName(of: line), below: above.map(shortName))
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
        if !isDirty, saved.allSatisfy(\.isHidden), cleaned.isEmpty { adopt(); reload(); return true }
        guard let created = context.feedbackRouter.perform({ try save(keepingName(cleaned)) }) else { return false }
        isDirty = false
        adopt()
        context.pageHistory.remember(created, for: lines, in: store)
        reload()
        return true
    }

    /// The name that a task had before the typing that goes on in its line.
    private func nameBeforeTyping(in id: UUID) -> String? {
        guard typing?.lineID == id, let line = typing?.original, line.taskID != nil, !line.isStep, !line.isBlank else { return nil }
        return line.text
    }

    /// A task whose name was deleted altogether has the one from before the typing, also where a part of it was saved.
    private func keepingName(_ lines: [PageEditorLine]) -> [PageEditorLine] {
        guard let id = typing?.lineID, let name = nameBeforeTyping(in: id),
              let index = lines.firstIndex(where: { $0.id == id }), lines[index].isBlank
        else { return lines }
        var lines = lines
        lines[index].text = name
        return lines
    }

    /// The caret leaves a deleted name: nothing was done that could be taken back.
    private func keepName() {
        let kept = keepingName(lines)
        guard kept != lines, let typing else { return }
        lines = kept; isDirty = true
        self.typing = nil
        guard let undoManager = context.undoManager, !undoManager.isUndoing, !undoManager.isRedoing else { return }
        typing.steps.forEach(undoManager.forgetSteps)
        undoManager.showNotRenamed(lines.first { $0.id == typing.lineID }?.text ?? "")
    }

    private func save(_ next: [PageEditorLine], discarding: Set<UUID> = []) throws -> Set<UUID> {
        // The line with the caret is stored once it would stay without that.
        let isKept = next.cleaningEmptyDrafts(keeping: nil).contains { $0.id == editingLine }
        let next = isKept ? next : next.filter { $0.id != editingLine }
        // Undo may bring a line back that is hidden by now.
        let shown = Set(next.map(\.id))
        let created = try store.savePageLines(
            page: page, from: saved, to: next + hidden.filter { !shown.contains($0.id) }, editing: editingLine,
            discarding: discarding.union(emptiedTasks)
        )
        emptiedTasks = []
        return created
    }

    func adopt() {
        saved = storedLines()
        hidden = saved.filter(\.isHidden)
        var next = saved.filter { !$0.isHidden }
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

    private func place(_ new: [PageEditorLine]) -> [PageEditorLine] {
        let all = new.placed(after: lines, among: hidden)
        if hidden.isEmpty == false { hidden = all.filter(\.isHidden) }
        return all.filter { !$0.isHidden }
    }

    /// `restores` lines that already have their places. When that cannot be saved, nothing changes and it returns why.
    @discardableResult
    func edit(
        _ new: [PageEditorLine], focus: (id: UUID, offset: Int)?, discarding: Set<UUID> = [], name: String,
        message: String? = nil, restores: Bool = false
    ) -> Error? {
        let new = keepingName(restores ? new : place(new))
        keepName()
        let visible = isVisibleOnScreen
        let focus = visible ? focus : nil
        // The list may not drop the row that has the keyboard: it would show other rows twice.
        if focus == nil, visible { view.endEditing(true) }
        pendingSave?.cancel(); pendingSave = nil
        let before = lines
        let former = editingLine
        for line in before where line.taskID != nil { formerTasks[line.id] = line }
        lines = new; editingLine = focus?.id; typing = nil; isDirty = true
        let cleaned = lines.cleaningEmptyDrafts(keeping: editingLine)
        do {
            let created = try save(cleaned, discarding: discarding)
            isDirty = false
            adopt()
            context.pageHistory.remember(created, for: lines, in: store)
        } catch {
            if restores {
                lines = before; editingLine = former; isDirty = false
                adopt()
                reload()
                return error
            }
            context.feedbackRouter.present(error)
        }
        // Skip registering steps that only add/drop empty drafts or leave persisted lines identical.
        if before.hasSamePersistedContent(as: new) == false {
            if message == nil, let step = context.pageHistory.step(ofBlankLine: former, on: page, showing: before, in: context) {
                step.goOn(to: new, lineID: focus?.id)
                if step.before.hasSamePersistedContent(as: new) { context.undoManager?.forgetSteps(of: step) }
            } else {
                let step = PageHistory.Step(name: name, page: page, before: before, after: new, lineID: focus?.id)
                context.pageHistory.record(step, in: context, message: message)
            }
        }

        if let focus, let existing = textView(for: focus.id), !existing.isFirstResponder { existing.becomeFirstResponder() }
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        if let focus { focusLine(focus.id, offset: focus.offset) }
        updateToolbarKind()
        return nil
    }

    /// Another line than the one with the caret may change, so the caret stays.
    func commit(name: String, message: String? = nil, _ transform: ([PageEditorLine]) -> [PageEditorLine]) {
        let next = transform(lines)
        if next != lines { edit(next, focus: caret(in: next), name: name, message: message) }
    }

    private func caret(in target: [PageEditorLine]) -> (id: UUID, offset: Int)? {
        guard let id = editingLine, let line = target.first(where: { $0.id == id }) else { return nil }
        let end = (line.text as NSString).length
        // If the editing line's text was replaced (e.g. step edit or undo), move caret to its end.
        if lines.first(where: { $0.id == id })?.text != line.text {
            return (id, end)
        }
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

    /// Says in which line something was done, or on which page where that has no text.
    private func undoName(_ key: String, in id: UUID) -> String {
        let name = keepingName(lines).first { $0.id == id && !$0.isBlank }.map(shortName) ?? PageHistory.name(of: page, in: store)
        return String(format: AppStrings.localized(key), name)
    }

    /// Says what was done to a line as a whole. One without text is named by its kind.
    private func undoName(_ key: String, line id: UUID) -> String {
        let name = keepingName(lines).first { $0.id == id }.map { line in
            line.isBlank
                ? String(format: AppStrings.localized("undo.editor.emptyLineFormat"), AppStrings.localized(line.kind.titleKey))
                : shortName(of: line)
        }
        return String(format: AppStrings.localized(key), name ?? "")
    }

    /// Names the task: what is left of a step while it is typed says nothing.
    private func stepName(of line: PageEditorLine) -> String {
        String(format: AppStrings.localized("undo.editor.editStepFormat"), line.task?.title ?? "")
    }

    private func shortName(of line: PageEditorLine) -> String {
        let text = UserText.singleLine(line.text)
        return text.count > 20 ? text.prefix(20) + "…" : text
    }

    func prepareForPageSwitch() {
        view.endEditing(true); editingLine = nil; typing = nil
        needsRevealEditingLine = false
        lastViewportMetrics = nil
        settle()
        pendingSave?.cancel(); pendingSave = nil
        lines = []; saved = []; hidden = []; isDirty = false; formerTasks = [:]
    }

    var isVisibleOnScreen: Bool {
        guard isViewLoaded, let window = view.window else { return false }
        var ancestor: UIView? = view
        while let current = ancestor {
            if current.isHidden || current.alpha <= 0.01 { return false }
            ancestor = current.superview
        }
        guard let topmost = window.rootViewController?.topmostPresented else { return true }
        return self === topmost || isDescendant(of: topmost)
    }

    private func isDescendant(of ancestor: UIViewController) -> Bool {
        var current = parent
        while let candidate = current {
            if candidate === ancestor { return true }
            current = candidate.parent
        }
        return false
    }

    func focusFirstBodyLine() {
        if lines.isEmpty { adopt() }
        guard let first = lines.first else { return }
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(first.id, offset: 0)
        updateToolbarKind()
    }

    func restore(_ step: PageHistory.Step) throws {
        pendingSave?.cancel(); pendingSave = nil
        if !isDirty { adopt() }
        if let line = lines.first(where: { $0.id == editingLine }) {
            textView(for: line.id)?.discardComposition(keeping: line.text)
        }
        let (restored, discarding) = context.pageHistory.resolve(
            lines.takingBack(from: step.after, to: step.before),
            from: lines,
            isUndo: context.undoManager?.isUndoing == true
        )
        // Blank lines at the end go, other than the one with the caret.
        let focus = caret(in: restored) ?? caretBeforeRemovedLine(in: restored)
        let kept = Set(restored.cleaningEmptyDrafts(keeping: nil).map(\.id))
        var next = restored.filter { kept.contains($0.id) || $0.id == focus?.id }
        // That one is as blank as the page below it, without the circle of a task.
        if let focus, !kept.contains(focus.id) { next = next.settingKind(.text, for: focus.id) }
        let error = edit(
            next, focus: focus, discarding: discarding, name: step.name, restores: true
        )
        if let error { throw error }
    }

    // MARK: - Text, Toolbar & Drag Callbacks

    func didBeginEditing(_ id: UUID) {
        let changed = editingLine != id
        editingLine = id
        if typing?.lineID != id { typing = nil }
        needsRevealEditingLine = true
        updateToolbarKind()
        if showsChipsForEditingTask, changed { reload() }
        viewIfLoaded?.setNeedsLayout()
    }

    /// What is typed into a line in one go is one step. It begins with the first
    /// character composed, so undoing half-way drops those and not the step before.
    private func beginTypingStep(_ text: String, for id: UUID) {
        guard let idx = lines.firstIndex(where: { $0.id == id }) else { return }
        // The word that an input method puts in place of its letters is shorter than those.
        let isDeleting = typing?.isComposing != true && text.utf16.count < lines[idx].text.utf16.count
        let isComposing = textView(for: id)?.markedTextRange != nil
        let goesOn = typing.map { typing in
            typing.lineID == id && !typing.steps.isEmpty && (
                typing.isComposing || (typing.isDeleting == isDeleting && Date().timeIntervalSince(typing.changedAt) < 2)
            )
        } ?? false
        defer {
            typing?.changedAt = Date()
            typing?.isComposing = isComposing
            if !isComposing { typing?.isDeleting = isDeleting }
        }
        if goesOn { return }
        let before = lines
        var after = lines
        after[idx].text = text
        guard before.hasSamePersistedContent(as: after) == false else { return }
        if let step = context.pageHistory.step(ofBlankLine: id, on: page, showing: before, in: context) {
            step.goOn(to: after, lineID: id)
            goOnTyping(in: id, with: step)
        } else {
            let name = after[idx].isStep ? stepName(of: after[idx]) : undoName("undo.editor.typeFormat", in: id)
            let step = PageHistory.Step(name: name, page: page, before: before, after: after, lineID: id)
            context.pageHistory.record(step, in: context)
            goOnTyping(in: id, with: step)
        }
    }

    private func goOnTyping(in id: UUID, with step: PageHistory.Step) {
        if typing?.lineID != id { typing = Typing(lineID: id, original: step.before.first { $0.id == id }, steps: []) }
        if typing?.step !== step { typing?.steps.append(step) }
    }

    func didChangeText(_ text: String, for id: UUID) {
        guard let idx = lines.firstIndex(where: { $0.id == id }) else { return }
        beginTypingStep(text, for: id)
        typing?.step?.type(text, in: id)
        lines[idx].text = text
        if let taskID = lines[idx].taskID, lines[idx].isBlank, context.pageHistory.hasCreated(taskID, in: id),
           nameBeforeTyping(in: id) == nil, !lines[idx].isStep, canConvertOrRemoveLine(lines[idx])
        {
            emptiedTasks.insert(taskID)
            lines[idx].taskID = nil
        }
        if let step = typing?.step, step.before.hasSamePersistedContent(as: lines) {
            // Nothing is left of it to take back.
            context.undoManager?.forgetSteps(of: step)
            typing?.steps.removeLast()
        }
        if lines[idx].isStep {
            typing?.step?.name = stepName(of: lines[idx])
        } else if let before = typing?.step?.before.first(where: { $0.id == id && $0.isBlank == false }) {
            // What is left of a text while it is deleted says nothing.
            typing?.step?.name = String(format: AppStrings.localized("undo.editor.typeFormat"), shortName(of: before))
        } else if lines[idx].isBlank == false {
            typing?.step?.name = undoName(lines[idx].kind == .task ? "undo.task.createdFormat" : "undo.editor.typeFormat", in: id)
        }
        isDirty = true
        saveTypingSoon()
    }

    func didEndEditing(_ id: UUID) {
        let wasEditing = editingLine == id
        if wasEditing { editingLine = nil }
        if typing?.lineID == id { keepName() }
        typing = nil
        // An emptied step is cleared only now; the reload must not read it back before that.
        if let line = lines.first(where: { $0.id == id }), line.isStep, line.isBlank {
            isDirty = true
            context.undoManager?.showToast(String(format: AppStrings.localized("undo.editor.stepClearedFormat"), line.task?.title ?? ""))
        }
        if showsChipsForEditingTask, wasEditing { reload() }
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in self?.settle() }
    }

    func didLeave(_ id: UUID, isDown: Bool, x: CGFloat) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        let next = index + (isDown ? 1 : -1)
        // The first and the last line have nothing beyond them, so the caret goes to the end there.
        guard lines.indices.contains(next) else { textView(for: id)?.setCaret(utf16Offset: isDown ? .max : 0); return }
        focusLine(lines[next].id, offset: 0)
        textView(for: lines[next].id)?.setCaret(atWindowX: x, inLastRow: !isDown)
    }

    func didReturn(on id: UUID, range: NSRange) {
        guard let line = lines.first(where: { $0.id == id }),
              let r = lines.splitting(lineID: id, replacing: range)
        else { return }
        let name = if line.kind != .text, line.isEmptyDraft {
            undoName(line.parentID != nil ? "undo.editor.outdentFormat" : "undo.editor.makeTextFormat", line: id)
        } else {
            undoName("undo.editor.newLineFormat", in: id)
        }
        edit(r.lines, focus: r.focus, name: name)
    }

    func didPaste(_ parts: [String], into id: UUID, range: NSRange) {
        guard let r = lines.pasting(parts: parts, into: id, replacing: range) else { return }
        edit(r.lines, focus: r.focus, name: undoName("undo.editor.pasteFormat", in: id))
    }

    func didBackspaceAtStart(on id: UUID) {
        guard let line = lines.first(where: { $0.id == id }) else { return }
        // A held key clears a name and goes on, so it never takes the task.
        if nameBeforeTyping(in: id) != nil { return }
        // Outdenting a nested task does not delete or convert it; only converting a top-level task to text checks protection.
        if line.kind == .task, line.parentID == nil, !canConvertOrRemoveLine(line) {
            // Once, while Delete is held down.
            if context.feedbackRouter.current == nil {
                context.feedbackRouter.present(ProjectPageMutationError.cannotRemoveTaskWithContent)
            }
            return
        }
        guard let r = lines.mergingUp(lineID: id) else { return }
        let name: String = if line.kind == .task, line.parentID != nil {
            undoName("undo.editor.outdentFormat", line: id)
        } else if line.kind != .text {
            undoName("undo.editor.makeTextFormat", line: id)
        } else {
            undoName("undo.editor.mergeLinesFormat", in: line.isBlank ? r.focus.id : id)
        }
        edit(r.lines, focus: r.focus, name: name)
    }

    func didIndent(_ id: UUID) {
        guard supportsIndentation, let next = lines.indenting(lineID: id) else { return }
        edit(next, focus: caret(in: next), name: undoName("undo.editor.indentFormat", line: id))
    }

    func didOutdent(_ id: UUID) {
        guard supportsIndentation, let next = lines.outdenting(lineID: id) else { return }
        edit(next, focus: caret(in: next), name: undoName("undo.editor.outdentFormat", line: id))
    }

    func performOnLine(_ id: UUID, _ action: (PageEditorViewController, PageEditorLine) -> Void) {
        finishEditing()
        if let line = lines.first(where: { $0.id == id }) { action(self, line) }
    }

    /// A Return still queued moves on to a new line while the caret leaves, so no line is left as the edited one.
    func finishEditing() {
        view.endEditing(true); editingLine = nil; settle()
    }

    func swapNext(currentID: UUID, with candidateID: UUID) {
        // The first open line is the next one, so it has to move.
        let names = [candidateID, currentID].compactMap { id in lines.first { $0.id == id }.map(shortName) }
        guard names.count == 2 else { return }
        commit(
            name: undoName("undo.task.moveFormat", line: candidateID),
            message: String(format: AppStrings.localized("page.notice.nextMovedFormat"), names[0], names[1])
        ) { $0.moving(lineID: candidateID, before: currentID) }
        scrollToRow(Self.rowPrefix + candidateID.uuidString, at: .centeredVertically, animated: true)
    }

    func menuElements(for id: UUID) -> [UIMenuElement] {
        guard let line = lines.first(where: { $0.id == id }) else { return [] }
        return RowAction.menu(actions(for: line))?.children ?? []
    }

    override func willChangeMultiSelecting(_ isMultiSelecting: Bool) {
        guard isMultiSelecting else { return }
        let hadEditingLine = editingLine != nil
        finishEditing()
        if hadEditingLine { reload() }
    }

    @objc private func handleTapOnBlank(_ gesture: UITapGestureRecognizer) {
        guard isMultiSelecting == false else { return }
        let point = gesture.location(in: collectionView)
        guard let docSection = index(ofSection: Self.documentSectionID) else { return }
        if let first = lines.first,
           let firstFrame = cell(forRow: Self.rowPrefix + first.id.uuidString)?.frame,
           point.y < firstFrame.minY
        {
            // Not between the sections before it.
            let before = docSection > 0 ? collectionView.numberOfItems(inSection: docSection - 1) - 1 : -1
            let start = before < 0 ? 0 : collectionView.layoutAttributesForItem(at: [docSection - 1, before])?.frame.maxY ?? 0
            if point.y >= start { focusLine(first.id, offset: 0) }
            return
        }
        if isInLaterSection(point, after: docSection) { return }
        beginLastLine()
    }

    /// Puts the caret into an empty line at the end.
    private func beginLastLine() {
        if let last = lines.last, last.isEmptyDraft { focusLine(last.id, offset: 0); return }
        if isDirty { settle() }
        let (next, id) = lines.appendingEmptyTextLine()
        lines = place(next); editingLine = id
        UIView.performWithoutAnimation { reload(); updatePropertiesIfNeeded() }
        focusLine(id, offset: 0); updateToolbarKind()
    }

    /// The space down to what follows the document still belongs to it.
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
        return (minY ... max(minY, collectionView.contentSize.height)).contains(point.y)
    }

    private func didSelectKindSegment() {
        let kinds: [PageLineKind] = [.text, .heading, .task]
        guard let id = editingLine, kinds.indices.contains(kindControl.selectedSegmentIndex) else { return }
        setKind(kinds[kindControl.selectedSegmentIndex], of: id)
    }

    func beginLastTask() {
        view.endEditing(true)
        beginLastLine()
        if let id = editingLine { setKind(.task, of: id) }
    }

    private func setKind(_ chosen: PageLineKind, of id: UUID) {
        var next = lines.settingKind(chosen, for: id)
        if let index = next.firstIndex(where: { $0.id == id }), next[index].kind == .task, next[index].taskID == nil,
           let former = formerTasks[id]
        {
            next[index].taskID = former.taskID
            next[index].isStep = former.isStep
        }
        if next != lines {
            let key = switch chosen {
            case .text: "undo.editor.makeTextFormat"
            case .heading: "undo.editor.makeHeadingFormat"
            case .task: "undo.editor.makeTaskFormat"
            }
            edit(next, focus: (id, textView(for: id)?.selectedRange.location ?? 0), name: undoName(key, line: id))
        }
    }

    // MARK: - Format menu

    @objc func formatAsText(_: Any?) { editingLine.map { setKind(.text, of: $0) } }
    @objc func formatAsHeading(_: Any?) { editingLine.map { setKind(.heading, of: $0) } }
    @objc func formatAsTask(_: Any?) { editingLine.map { setKind(.task, of: $0) } }

    private static let formats: [Selector: PageLineKind] = [
        #selector(formatAsText): .text, #selector(formatAsHeading): .heading, #selector(formatAsTask): .task,
    ]

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        guard let kind = Self.formats[action] else { return super.canPerformAction(action, withSender: sender) }
        guard let line = lines.first(where: { $0.id == editingLine }) else { return false }
        return kind == .task || line.kind != .task || canConvertOrRemoveLine(line)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if let kind = Self.formats[command.action] { command.state = lines.first { $0.id == editingLine }?.kind == kind ? .on : .off }
    }

    @objc private func insertExistingTask() {
        let anchorID = editingLine
        // A closing sheet gives the caret back to the line that had it, not to the new one.
        view.endEditing(true); settle()
        pickExistingTask { [weak self] taskID, title in
            guard let self else { return }
            if let existing = lines.first(where: { self.context.store.isSameTask($0.taskID, taskID) }) {
                scrollToRow(Self.rowPrefix + existing.id.uuidString, at: .centeredVertically, animated: true)
                context.undoManager?.showToast(String(format: AppStrings.localized("page.notice.alreadyOnDayFormat"), title))
                return
            }
            insertTask(taskID, title: title, after: anchorID)
        }
    }

    /// Without `anchorID` it goes to the end, and nothing gets the caret.
    /// `rowIDs` are those of the lines and of the row that the task was dragged from, in their order.
    func insertTask(_ taskID: UUID, title: String, after anchorID: UUID? = nil, inPlaceOf rowID: String? = nil, of rowIDs: [String] = [], message: String? = nil) {
        var next = lines.insertingTask(taskID: taskID, title: title, replacingOrAfter: anchorID)
        if let rowID, let id = next.first(where: { line in line.taskID == taskID && lines.contains { $0.id == line.id && $0.taskID == taskID } == false })?.id {
            let known = Set(next.map(\.id)).subtracting([id])
            next = next.reordered(rowIDs.compactMap { $0 == rowID ? id : Self.lineID(from: $0).flatMap { known.contains($0) ? $0 : nil } }, movedID: id)
        }
        let focus: (UUID, Int)? = anchorID == nil ? nil
            : next.first(where: { $0.taskID == taskID }).map { ($0.id, ($0.text as NSString).length) }
        let name = String(format: AppStrings.localized("undo.checklist.addedFormat"), title)
        edit(next, focus: focus, name: name, message: message)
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
        view.writePending()
        view.setCaret(utf16Offset: offset)
        needsRevealEditingLine = true
        viewIfLoaded?.setNeedsLayout()
    }

    /// Keeps the editing line (and any attribute chips below it) visible when focus
    /// enters a line or the list's viewport/content geometry changes.
    private func revealEditingLineIfNeeded() {
        let metrics = ViewportMetrics(
            boundsSize: collectionView.bounds.size,
            adjustedContentInset: collectionView.adjustedContentInset,
            contentSize: collectionView.contentSize
        )
        let changed = lastViewportMetrics != metrics
        lastViewportMetrics = metrics

        guard let id = editingLine else {
            needsRevealEditingLine = false
            return
        }
        // Absorb scroll-driven geometry changes without pulling the user back.
        guard !collectionView.isDragging, !collectionView.isDecelerating, needsRevealEditingLine || changed, let view = textView(for: id), view.isFirstResponder else { return }

        needsRevealEditingLine = false
        view.revealCaret()
        guard showsChipsForEditingTask, let cell = cell(forRow: Self.rowPrefix + id.uuidString), let caret = view.selectedTextRange?.end else { return }
        // After the caret, whose margin would push the chips back under the toolbar on a low screen.
        var rect = cell.frame
        rect.origin.y = view.convert(view.caretRect(for: caret), to: collectionView).minY
        rect.size.height = cell.frame.maxY + 8 - rect.minY
        guard rect.height <= collectionView.bounds.inset(by: collectionView.adjustedContentInset).height else { return }
        collectionView.scrollRectToVisible(rect, animated: false)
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
        let canBecomeText = line.kind != .task || canConvertOrRemoveLine(line)
        for segment in 0 ... 1 { kindControl.setEnabled(canBecomeText, forSegmentAt: segment) }
        if supportsIndentation {
            outdentToolbarItem.isEnabled = lines.canOutdent(lineID: id)
            indentToolbarItem.isEnabled = lines.canIndent(lineID: id)
        } else {
            // A line that is a task already takes no other.
            existingTaskToolbarItem.isHidden = line.taskID != nil
        }
    }

    private func swapOptions(excluding lineID: UUID) -> [(id: UUID, title: String)] {
        lines.compactMap { $0.id != lineID && $0.task?.isCompleted == false && $0.task?.timerKind != nil ? ($0.id, $0.text) : nil }
    }

    nonisolated static func rowID(for lineID: UUID) -> String {
        rowPrefix + lineID.uuidString
    }

    nonisolated static func lineID(from rowID: String) -> UUID? {
        rowID.hasPrefix(rowPrefix) ? UUID(uuidString: String(rowID.dropFirst(rowPrefix.count))) : nil
    }

    private static func insets(for line: PageEditorLine) -> NSDirectionalEdgeInsets {
        line.task?.isNext == true
            ? .init(top: 18, leading: 28, bottom: 18, trailing: 28)
            : .init(top: 0, leading: 16, bottom: 0, trailing: line.kind == .task ? 12 : 16)
    }
}
