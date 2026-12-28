import SnapKit
import UIKit

/// Document-style inline line editor backed by `UICollectionView` + diffable
/// data source. Owns no concept of dates or SwiftData; callers provide lines
/// and optional leading/trailing `ListSection`s (e.g. off-page timer banner,
/// Quick Start, collapsible records, countdowns).
final class PageEditorViewController: UIViewController,
    UICollectionViewDelegate,
    UICollectionViewDragDelegate,
    UICollectionViewDropDelegate
{
    nonisolated enum SectionID: Hashable, Sendable {
        case leading(String)
        case document
        case trailing(String)
    }

    nonisolated enum ItemID: Hashable, Sendable {
        case line(UUID)
        case blankTail
        case row(String)
    }

    private typealias DataSource = UICollectionViewDiffableDataSource<SectionID, ItemID>
    private typealias Snapshot = NSDiffableDataSourceSnapshot<SectionID, ItemID>

    private static let maximumDocumentWidth: CGFloat = 760
    private static let maximumGroupWidth: CGFloat = 840
    private static let autosaveDelay: Duration = .milliseconds(350)

    weak var delegate: PageEditorDelegate?

    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private lazy var dataSource = makeDataSource()
    private lazy var accessoryBar = makeAccessoryBar()

    private var leadingSections: [ListSection] = []
    private var trailingSections: [ListSection] = []
    private var supplementarySectionsByID: [SectionID: ListSection] = [:]
    private var supplementaryRowsByID: [String: ListRow] = [:]

    /// Persisted lines supplied by the owner.
    private var persistedLines: [PageEditorLine] = []
    /// Synthetic unsaved draft line shown on a blank page or after tapping the
    /// blank tail below the last line.
    private var trailingDraftLine: PageEditorLine?
    /// Combined lines rendered right now.
    private var displayedLines: [PageEditorLine] = []
    private var displayedLineByID: [UUID: PageEditorLine] = [:]
    /// Last lines actually applied to the collection view (for accurate diffing).
    private var renderedLineByID: [UUID: PageEditorLine] = [:]

    /// Currently edited line ID and unsaved live text buffer.
    private var editingLineID: UUID?
    private var dirtyLine: (id: UUID, text: String)?
    private var autosaveTask: Task<Void, Never>?
    private var pendingFocus: (lineID: UUID, offset: Int)?
    private var isHoldingUpdates = false
    private var hasAppliedInitialSnapshot = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.selfSizingInvalidation = .enabledIncludingConstraints
        view.addSubview(collectionView)

        view.keyboardLayoutGuide.usesBottomSafeArea = false
        collectionView.snp.makeConstraints { make in
            make.top.horizontalEdges.equalToSuperview()
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top)
        }
        setContentScrollView(collectionView)

        let resignNames: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
        ]
        for name in resignNames {
            NotificationCenter.default.addObserver(self, selector: #selector(handleAppResign), name: name, object: nil)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        flushPendingEdits()
    }

    deinit {
        autosaveTask?.cancel()
    }

    // MARK: - Public API

    func apply(
        lines: [PageEditorLine],
        leadingSections: [ListSection] = [],
        trailingSections: [ListSection] = [],
        animating: Bool = true
    ) {
        persistedLines = lines
        self.leadingSections = leadingSections
        self.trailingSections = trailingSections

        // Once a draft line appears in persisted lines, promote it cleanly.
        if let draft = trailingDraftLine, lines.contains(where: { $0.id == draft.id }) {
            trailingDraftLine = nil
        }

        rebuildDisplayedLines()
        applySnapshot(animating: animating && hasAppliedInitialSnapshot && isHoldingUpdates == false)
        hasAppliedInitialSnapshot = true

        if let editingLineID, let line = displayedLineByID[editingLineID] {
            accessoryBar.update(activeKind: line.kind)
        }

        if let pending = pendingFocus, displayedLineByID[pending.lineID] != nil {
            pendingFocus = nil
            focusLine(pending.lineID, atOffset: pending.offset)
        }
    }

    /// Saves any pending typed text immediately before switching days,
    /// leaving the screen, or opening a picker/sheet.
    func flushPendingEdits() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard let dirty = dirtyLine else { return }
        dirtyLine = nil
        guard let line = displayedLineByID[dirty.id] else { return }
        delegate?.pageEditor(self, didChangeText: dirty.text, for: line)
    }

    /// Resets transient editing state when switching to an entirely different
    /// page (e.g. another calendar day).
    func prepareForPageSwitch() {
        flushPendingEdits()
        view.endEditing(true)
        editingLineID = nil
        trailingDraftLine = nil
        pendingFocus = nil
        hasAppliedInitialSnapshot = false
    }

    func focusLine(_ lineID: UUID, atOffset offset: Int? = nil) {
        let item = ItemID.line(lineID)
        guard let indexPath = dataSource.indexPath(for: item) else {
            pendingFocus = (lineID, offset ?? 0)
            return
        }
        if collectionView.cellForItem(at: indexPath) == nil {
            collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
        }
        guard let cell = collectionView.cellForItem(at: indexPath) as? PageLineCell else {
            pendingFocus = (lineID, offset ?? 0)
            return
        }
        cell.textView.becomeFirstResponder()
        let targetOffset = offset ?? (cell.textView.text as NSString).length
        cell.textView.setCaretOffset(targetOffset)
        cell.textView.revealCaret()
    }

    func scrollToTop() {
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: true)
    }

    @objc private func handleAppResign() {
        flushPendingEdits()
    }

    // MARK: - Snapshot & Layout

    private func rebuildDisplayedLines() {
        var combined = persistedLines
        if combined.isEmpty {
            if trailingDraftLine == nil {
                trailingDraftLine = PageEditorLine(
                    id: UUID(),
                    kind: .text,
                    text: "",
                    taskInfo: nil,
                    sortOrder: SortOrderPolicy.step,
                    isDraft: true
                )
            }
            if let draft = trailingDraftLine {
                combined.append(draft)
            }
        } else if let draft = trailingDraftLine {
            combined.append(draft)
        }
        displayedLines = combined
        displayedLineByID = Dictionary(uniqueKeysWithValues: combined.map { ($0.id, $0) })
    }

    private func applySnapshot(animating: Bool) {
        guard isHoldingUpdates == false else { return }

        let oldLineByID = renderedLineByID
        let oldRows = supplementaryRowsByID
        let oldSections = supplementarySectionsByID

        var newSuppSections: [SectionID: ListSection] = [:]
        var newSuppRows: [String: ListRow] = [:]
        for section in leadingSections {
            newSuppSections[.leading(section.id)] = section
            for row in section.rows { newSuppRows[row.id] = row }
        }
        for section in trailingSections {
            newSuppSections[.trailing(section.id)] = section
            for row in section.rows { newSuppRows[row.id] = row }
        }

        var snapshot = Snapshot()
        for section in leadingSections {
            let sid = SectionID.leading(section.id)
            snapshot.appendSections([sid])
            snapshot.appendItems(section.rows.map { .row($0.id) }, toSection: sid)
        }

        snapshot.appendSections([.document])
        snapshot.appendItems(displayedLines.map { .line($0.id) } + [.blankTail], toSection: .document)

        for section in trailingSections {
            let sid = SectionID.trailing(section.id)
            snapshot.appendSections([sid])
            snapshot.appendItems(section.rows.map { .row($0.id) }, toSection: sid)
        }

        let currentSnapshot = dataSource.snapshot()
        let existingItems = Set(currentSnapshot.itemIdentifiers)

        var toReconfigure: [ItemID] = []
        for line in displayedLines {
            let item = ItemID.line(line.id)
            guard existingItems.contains(item) else { continue }
            guard let old = oldLineByID[line.id] else {
                toReconfigure.append(item)
                continue
            }
            if line.id == editingLineID {
                // Keep the focused text view untouched while typing unless kind
                // or task presentation (checkbox, timer, Next Up, metadata) changed.
                if old.kind == line.kind, old.taskInfo == line.taskInfo {
                    continue
                }
            } else if old == line {
                continue
            }
            toReconfigure.append(item)
        }
        if existingItems.contains(.blankTail) {
            toReconfigure.append(.blankTail)
        }
        for (id, newRow) in newSuppRows {
            let item = ItemID.row(id)
            guard existingItems.contains(item) else { continue }
            if let old = oldRows[id],
               newRow.content != nil,
               newRow.content == old.content,
               newRow.isStale == old.isStale,
               newRow.isExpanded == old.isExpanded
            {
                continue
            }
            toReconfigure.append(item)
        }
        if toReconfigure.isEmpty == false {
            snapshot.reconfigureItems(toReconfigure)
        }

        renderedLineByID = displayedLineByID
        supplementarySectionsByID = newSuppSections
        supplementaryRowsByID = newSuppRows

        let structureChanged = currentSnapshot.itemIdentifiers != snapshot.itemIdentifiers
            || currentSnapshot.sectionIdentifiers != snapshot.sectionIdentifiers
        let shouldAnimate = animating && structureChanged && view.window != nil && UIAccessibility.isReduceMotionEnabled == false
        dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
        refreshVisibleSupplements(oldSections: oldSections)
    }

    private func refreshVisibleSupplements(oldSections: [SectionID: ListSection]) {
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: kind) {
                guard let sectionID = dataSource.sectionIdentifier(for: indexPath.section),
                      let cell = collectionView.supplementaryView(forElementKind: kind, at: indexPath)
                      as? UICollectionViewListCell
                else { continue }
                _ = oldSections[sectionID]
                configureSupplement(cell, kind: kind, sectionID: sectionID)
            }
        }
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] index, environment in
            guard let self, let sectionID = dataSource.sectionIdentifier(for: index) else { return nil }
            switch sectionID {
            case .document:
                var config = UICollectionLayoutListConfiguration(appearance: .plain)
                config.backgroundColor = .clear
                config.showsSeparators = false
                config.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
                    self?.documentTrailingSwipe(at: indexPath)
                }
                let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
                let width = environment.container.effectiveContentSize.width
                let spare = max(0, width - Self.maximumDocumentWidth) / 2
                section.contentInsets = NSDirectionalEdgeInsets(
                    top: leadingSections.isEmpty ? 8 : 4,
                    leading: spare,
                    bottom: 0,
                    trailing: spare
                )
                return section

            case .leading, .trailing:
                var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
                config.backgroundColor = .clear
                if let listSection = supplementarySectionsByID[sectionID] {
                    let hasHeader = listSection.header != nil || listSection.headerConfiguration != nil
                    config.headerMode = hasHeader ? .supplementary : .none
                    config.footerMode = listSection.footer == nil ? .none : .supplementary
                }
                config.leadingSwipeActionsConfigurationProvider = { [weak self] in
                    self?.supplementarySwipe(at: $0, side: \.leadingSwipe)
                }
                config.trailingSwipeActionsConfigurationProvider = { [weak self] in
                    self?.supplementarySwipe(at: $0, side: \.trailingSwipe)
                }
                let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
                let covered = environment.container.effectiveContentInsets
                let margins = systemMinimumLayoutMargins
                let width = environment.container.contentSize.width
                    - covered.leading - margins.leading - covered.trailing - margins.trailing
                let spare = max(0, width - Self.maximumGroupWidth) / 2
                section.contentInsets.leading = covered.leading + margins.leading + spare
                section.contentInsets.trailing = covered.trailing + margins.trailing + spare
                if case .leading = sectionID {
                    section.contentInsets.top = 12
                    section.contentInsets.bottom = 4
                }
                return section
            }
        }
    }

    private func makeDataSource() -> DataSource {
        let lineCell = UICollectionView.CellRegistration<PageLineCell, UUID> { [weak self] cell, _, lineID in
            self?.configureLineCell(cell, lineID: lineID)
        }
        let tailCell = UICollectionView.CellRegistration<PageBlankTailCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            let height: CGFloat = trailingSections.isEmpty ? 220 : 88
            cell.configure(minimumHeight: height) { [weak self] in
                self?.handleTapBlankTail()
            }
        }
        let rowCell = UICollectionView.CellRegistration<PageSupplementaryRowCell, String> { [weak self] cell, _, rowID in
            self?.configureSupplementaryCell(cell, rowID: rowID)
        }
        let headerReg = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] cell, kind, indexPath in
            guard let self, let sectionID = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            configureSupplement(cell, kind: kind, sectionID: sectionID)
        }
        let footerReg = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter
        ) { [weak self] cell, kind, indexPath in
            guard let self, let sectionID = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            configureSupplement(cell, kind: kind, sectionID: sectionID)
        }

        let source = DataSource(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case let .line(id):
                collectionView.dequeueConfiguredReusableCell(using: lineCell, for: indexPath, item: id)
            case .blankTail:
                collectionView.dequeueConfiguredReusableCell(using: tailCell, for: indexPath, item: ())
            case let .row(id):
                collectionView.dequeueConfiguredReusableCell(using: rowCell, for: indexPath, item: id)
            }
        }
        source.supplementaryViewProvider = { collectionView, kind, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(
                using: kind == UICollectionView.elementKindSectionHeader ? headerReg : footerReg,
                for: indexPath
            )
        }
        return source
    }

    private func makeAccessoryBar() -> PageEditorAccessoryBar {
        let bar = PageEditorAccessoryBar()
        bar.onSelectKind = { [weak self] kind in
            self?.handleToolbarKind(kind)
        }
        bar.onInsertExistingTask = { [weak self] in
            self?.handleToolbarInsertExistingTask()
        }
        bar.onDismissKeyboard = { [weak self] in
            self?.flushPendingEdits()
            self?.view.endEditing(true)
        }
        return bar
    }

    // MARK: - Cell Configuration

    private func configureLineCell(_ cell: PageLineCell, lineID: UUID) {
        guard let line = displayedLineByID[lineID] else { return }
        let placeholder: String? = if displayedLines.count == 1, line.kind == .text, line.text.isEmpty {
            AppStrings.localized("page.placeholder.writeSomething")
        } else if line.kind == .heading, line.text.isEmpty {
            AppStrings.localized("page.placeholder.heading")
        } else if line.kind == .task, line.text.isEmpty {
            AppStrings.localized("page.placeholder.task")
        } else {
            nil
        }

        cell.configure(
            line: line,
            placeholder: placeholder,
            accessoryBar: accessoryBar,
            callbacks: .init(
                onBeginEditing: { [weak self] in
                    self?.handleBeginEditing(lineID: lineID)
                },
                onEndEditing: { [weak self] in
                    self?.handleEndEditing(lineID: lineID)
                },
                onTextChange: { [weak self] text in
                    self?.handleTextChange(text, lineID: lineID)
                },
                onReturn: { [weak self] range in
                    self?.handleReturn(lineID: lineID, range: range)
                },
                onPasteMultiLine: { [weak self] range, parts in
                    self?.handlePasteMultiLine(lineID: lineID, range: range, parts: parts)
                },
                onBackspaceAtStart: { [weak self] in
                    self?.handleBackspaceAtStart(lineID: lineID) ?? false
                },
                onToggleComplete: { [weak self] in
                    guard let self else { return }
                    flushPendingEdits()
                    guard let current = displayedLineByID[lineID] else { return }
                    delegate?.pageEditor(self, didToggleTaskCompletion: current)
                },
                onTapTimer: { [weak self] in
                    guard let self else { return }
                    flushPendingEdits()
                    guard let current = displayedLineByID[lineID] else { return }
                    delegate?.pageEditor(self, didTapTimerFor: current)
                }
            )
        )
        cell.accessibilityCustomActions = lineAccessibilityActions(for: line)
    }

    private func configureSupplementaryCell(_ cell: PageSupplementaryRowCell, rowID: String) {
        guard let row = supplementaryRowsByID[rowID] else { return }
        var accessories = row.accessories
        if let icon = row.icon {
            cell.icon.configure(symbol: icon.symbol, tint: icon.tint, animated: cell.shownRowID == rowID)
            cell.icon.frame.size = cell.icon.intrinsicContentSize
            accessories.insert(.customView(configuration: .init(customView: cell.icon, placement: .leading())), at: 0)
        }
        if row.showsMenuButton {
            cell.menuButton.menu = RowAction.menu(row.menu)
            accessories.append(.customView(configuration: .init(
                customView: cell.menuButton, placement: .trailing(), reservedLayoutWidth: .custom(28)
            )))
        }
        cell.accessories = accessories
        cell.indentationLevel = row.indentationLevel
        cell.accessibilityIdentifier = row.identifier
        cell.accessibilityHint = row.accessibilityHint
        if row.onSelect == nil {
            cell.accessibilityTraits.remove(.button)
        } else {
            cell.accessibilityTraits.insert(.button)
        }
        cell.automaticallyUpdatesBackgroundConfiguration = false
        cell.configurationUpdateHandler = { [weak self] cell, state in
            guard let cell = cell as? PageSupplementaryRowCell,
                  let row = self?.supplementaryRowsByID[rowID]
            else { return }
            let update = {
                var state = state
                state.isFocused = false
                cell.contentConfiguration = row.configuration(state)
                var bg = row.background?(state) ?? UIBackgroundConfiguration.listCell()
                if row.background == nil {
                    bg.backgroundColor = state.isHighlighted ? .tertiarySystemFill : .secondarySystemBackground
                }
                cell.backgroundConfiguration = bg
            }
            if cell.shownRowID == rowID { update() } else { UIView.performWithoutAnimation(update) }
            cell.shownRowID = rowID
        }
        cell.setNeedsUpdateConfiguration()
    }

    private func configureSupplement(_ cell: UICollectionViewListCell, kind: String, sectionID: SectionID) {
        guard let section = supplementarySectionsByID[sectionID] else { return }
        if kind == UICollectionView.elementKindSectionHeader {
            if let config = section.headerConfiguration {
                cell.contentConfiguration = config
                return
            }
            var config = UIListContentConfiguration.header()
            config.text = section.header
            cell.contentConfiguration = config
            cell.accessibilityTraits = .header
        } else {
            var config = UIListContentConfiguration.footer()
            config.text = section.footer
            config.directionalLayoutMargins.bottom += 12
            cell.contentConfiguration = config
        }
    }

    // MARK: - Inline Editing Behavior

    private func handleBeginEditing(lineID: UUID) {
        if editingLineID != lineID {
            flushPendingEdits()
        }
        editingLineID = lineID
        if let line = displayedLineByID[lineID] {
            accessoryBar.update(activeKind: line.kind)
        }
    }

    private func handleEndEditing(lineID: UUID) {
        flushPendingEdits()
        if editingLineID == lineID {
            editingLineID = nil
        }
        // Clean up an empty trailing draft line when there are already persisted lines.
        if let draft = trailingDraftLine,
           draft.id == lineID,
           persistedLines.isEmpty == false,
           draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            trailingDraftLine = nil
            rebuildDisplayedLines()
            applySnapshot(animating: false)
        }
    }

    private func handleTextChange(_ text: String, lineID: UUID) {
        if trailingDraftLine?.id == lineID {
            trailingDraftLine = PageEditorLine(
                id: lineID,
                kind: trailingDraftLine?.kind ?? .text,
                text: text,
                taskInfo: trailingDraftLine?.taskInfo,
                sortOrder: trailingDraftLine?.sortOrder ?? SortOrderPolicy.step,
                isDraft: true
            )
            rebuildDisplayedLines()
        }
        dirtyLine = (lineID, text)
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.autosaveDelay)
            } catch {
                return
            }
            self?.flushPendingEdits()
        }
    }

    private func handleReturn(lineID: UUID, range: NSRange) {
        autosaveTask?.cancel()
        autosaveTask = nil
        dirtyLine = nil

        guard let line = displayedLineByID[lineID],
              let indexPath = dataSource.indexPath(for: .line(lineID)),
              let cell = collectionView.cellForItem(at: indexPath) as? PageLineCell
        else { return }

        let currentText = cell.textView.text ?? ""
        let nsText = currentText as NSString
        let clampedLocation = min(range.location, nsText.length)
        let clampedEnd = min(range.location + range.length, nsText.length)
        let before = nsText.substring(to: clampedLocation)
        let after = nsText.substring(from: clampedEnd)

        // Empty task line + Return -> convert back to body text.
        if line.kind == .task,
           line.taskInfo?.taskID == nil,
           currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            if trailingDraftLine?.id == lineID {
                trailingDraftLine = PageEditorLine(
                    id: lineID, kind: .text, text: "", taskInfo: nil, sortOrder: line.sortOrder, isDraft: true
                )
                rebuildDisplayedLines()
                applySnapshot(animating: false)
                accessoryBar.update(activeKind: .text)
                focusLine(lineID, atOffset: 0)
            } else {
                pendingFocus = (lineID, 0)
                delegate?.pageEditor(self, didSelectKind: .text, for: line, currentText: "")
            }
            return
        }

        // Pressing Return at start of a linked task inserts a clean text line above
        // so the task itself isn't split into an empty title.
        if line.kind == .task,
           line.taskInfo?.taskID != nil,
           before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            let newID = UUID()
            pendingFocus = (lineID, 0)
            delegate?.pageEditor(
                self,
                didSplitLine: line,
                firstText: currentText,
                insertBefore: true,
                newLineID: newID,
                newKind: .text,
                newText: ""
            )
            return
        }

        let newLineID = UUID()
        let newKind = line.kind
        pendingFocus = (newLineID, 0)
        trailingDraftLine = nil
        delegate?.pageEditor(
            self,
            didSplitLine: line,
            firstText: before,
            insertBefore: false,
            newLineID: newLineID,
            newKind: newKind,
            newText: after
        )
    }

    private func handlePasteMultiLine(lineID: UUID, range: NSRange, parts: [String]) {
        autosaveTask?.cancel()
        autosaveTask = nil
        dirtyLine = nil

        guard parts.count > 1,
              let line = displayedLineByID[lineID],
              let indexPath = dataSource.indexPath(for: .line(lineID)),
              let cell = collectionView.cellForItem(at: indexPath) as? PageLineCell
        else { return }

        let currentText = cell.textView.text ?? ""
        let nsText = currentText as NSString
        let clampedLocation = min(range.location, nsText.length)
        let clampedEnd = min(range.location + range.length, nsText.length)
        let prefix = nsText.substring(to: clampedLocation)
        let suffix = nsText.substring(from: clampedEnd)

        let updatedAnchor = prefix + parts[0]
        var newItems: [(id: UUID, kind: PageLineKind, text: String)] = []
        for idx in 1 ..< parts.count {
            let isLast = idx == parts.count - 1
            let lineText = isLast ? (parts[idx] + suffix) : parts[idx]
            newItems.append((id: UUID(), kind: line.kind, text: lineText))
        }
        if let last = newItems.last {
            let caretOffset = (parts[parts.count - 1] as NSString).length
            pendingFocus = (last.id, caretOffset)
        }
        trailingDraftLine = nil
        delegate?.pageEditor(
            self,
            didPasteMultiLineAfter: line,
            updatedAnchorText: updatedAnchor,
            additionalLines: newItems
        )
    }

    private func handleBackspaceAtStart(lineID: UUID) -> Bool {
        guard let index = displayedLines.firstIndex(where: { $0.id == lineID }) else { return false }
        let line = displayedLines[index]
        let liveText = liveTextForLine(lineID) ?? line.text

        // First line on the page: unformat heading or unlinked empty task to body text.
        if index == 0 {
            if line.kind == .heading || (line.kind == .task && line.taskInfo?.taskID == nil) {
                autosaveTask?.cancel()
                dirtyLine = nil
                pendingFocus = (lineID, 0)
                delegate?.pageEditor(self, didSelectKind: .text, for: line, currentText: liveText)
                return true
            }
            return false
        }

        // For a non-empty linked task line, Backspace at offset 0 unlinks it to body text first
        // (never deleting the task).
        if line.kind == .task, line.taskInfo?.taskID != nil, liveText.isEmpty == false {
            autosaveTask?.cancel()
            dirtyLine = nil
            pendingFocus = (lineID, 0)
            delegate?.pageEditor(self, didSelectKind: .text, for: line, currentText: liveText)
            return true
        }

        // Merge into previous line!
        autosaveTask?.cancel()
        autosaveTask = nil
        dirtyLine = nil

        let previous = displayedLines[index - 1]
        let previousText = liveTextForLine(previous.id) ?? previous.text
        let joinOffset = (previousText as NSString).length

        if trailingDraftLine?.id == lineID {
            trailingDraftLine = nil
            rebuildDisplayedLines()
            applySnapshot(animating: false)
            if liveText.isEmpty {
                focusLine(previous.id, atOffset: joinOffset)
            } else {
                pendingFocus = (previous.id, joinOffset)
                delegate?.pageEditor(self, didChangeText: previousText + liveText, for: previous)
            }
            return true
        }

        pendingFocus = (previous.id, joinOffset)
        delegate?.pageEditor(
            self,
            didMergeLine: line,
            intoPrevious: previous,
            mergedText: previousText + liveText
        )
        return true
    }

    private func handleToolbarKind(_ kind: PageLineKind) {
        guard let lineID = editingLineID, let line = displayedLineByID[lineID] else { return }
        let currentText = liveTextForLine(lineID) ?? line.text
        autosaveTask?.cancel()
        autosaveTask = nil
        dirtyLine = nil

        if line.isDraft, currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let taskInfo: PageEditorLine.TaskInfo? = kind == .task
                ? .init(
                    taskID: nil,
                    isCompleted: false,
                    accentColorHex: nil,
                    hasCustomStep: false,
                    metadataParts: [],
                    reason: nil,
                    isHighlightedNextUp: false,
                    isRunning: false,
                    runningSince: nil,
                    timerActionKind: nil,
                    swapCandidates: [],
                    runningAccessibilityIdentifier: nil
                )
                : nil
            trailingDraftLine = PageEditorLine(
                id: lineID,
                kind: kind,
                text: "",
                taskInfo: taskInfo,
                sortOrder: line.sortOrder,
                isDraft: true
            )
            rebuildDisplayedLines()
            applySnapshot(animating: false)
            accessoryBar.update(activeKind: kind)
            focusLine(lineID, atOffset: 0)
            return
        }

        let offset = currentCaretOffset(for: lineID)
        pendingFocus = (lineID, offset)
        trailingDraftLine = nil
        delegate?.pageEditor(self, didSelectKind: kind, for: line, currentText: currentText)
    }

    private func handleToolbarInsertExistingTask() {
        let activeLine = editingLineID.flatMap { displayedLineByID[$0] }
        flushPendingEdits()
        view.endEditing(true)
        delegate?.pageEditor(self, didRequestInsertExistingTaskAfter: activeLine)
    }

    private func handleTapBlankTail() {
        flushPendingEdits()
        if let last = displayedLines.last,
           last.kind == .text,
           (liveTextForLine(last.id) ?? last.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            focusLine(last.id, atOffset: 0)
            return
        }
        let nextOrder = SortOrderPolicy.after(displayedLines.map(\.sortOrder).max())
        let draft = PageEditorLine(
            id: UUID(),
            kind: .text,
            text: "",
            taskInfo: nil,
            sortOrder: nextOrder,
            isDraft: true
        )
        trailingDraftLine = draft
        rebuildDisplayedLines()
        applySnapshot(animating: false)
        focusLine(draft.id, atOffset: 0)
    }

    private func liveTextForLine(_ lineID: UUID) -> String? {
        guard let indexPath = dataSource.indexPath(for: .line(lineID)),
              let cell = collectionView.cellForItem(at: indexPath) as? PageLineCell
        else { return nil }
        return cell.textView.text
    }

    private func currentCaretOffset(for lineID: UUID) -> Int {
        guard let indexPath = dataSource.indexPath(for: .line(lineID)),
              let cell = collectionView.cellForItem(at: indexPath) as? PageLineCell
        else { return 0 }
        return cell.textView.selectedRange.location
    }

    // MARK: - Context Menu, Swipes, VoiceOver

    private func menuForLine(_ line: PageEditorLine) -> UIMenu? {
        guard line.isDraft == false else { return nil }
        var sections: [UIMenu] = []

        if line.kind == .task, let task = line.taskInfo, task.taskID != nil {
            if task.isHighlightedNextUp, task.swapCandidates.isEmpty == false {
                let swapMenu = UIMenu(
                    title: AppStrings.localized("page.menu.swapNextUp"),
                    image: UIImage(systemName: "arrow.up.arrow.down"),
                    children: task.swapCandidates.map { candidate in
                        UIAction(title: candidate.title) { [weak self] _ in
                            guard let self else { return }
                            flushPendingEdits()
                            delegate?.pageEditor(self, didSwapNextUp: line, with: candidate.lineID)
                        }
                    }
                )
                sections.append(UIMenu(options: .displayInline, children: [swapMenu]))
            }

            let primaryActions: [UIAction] = [
                UIAction(
                    title: AppStrings.localized("page.menu.editStep"),
                    image: UIImage(systemName: "pencil.line")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didRequestEditStep: line)
                },
                UIAction(
                    title: AppStrings.localized("page.menu.editEstimate"),
                    image: UIImage(systemName: "clock")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didRequestEditEstimate: line)
                },
                UIAction(
                    title: AppStrings.localized("page.menu.openTask"),
                    image: UIImage(systemName: "arrow.up.forward.square")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didRequestOpenTask: line)
                },
            ]
            sections.append(UIMenu(options: .displayInline, children: primaryActions))

            let removeAction = UIAction(
                title: AppStrings.localized("page.menu.removeFromToday"),
                image: UIImage(systemName: "minus.circle"),
                attributes: .destructive
            ) { [weak self] _ in
                guard let self else { return }
                flushPendingEdits()
                delegate?.pageEditor(self, didRequestRemoveLine: line)
            }
            sections.append(UIMenu(options: .displayInline, children: [removeAction]))
        } else {
            var convertActions: [UIAction] = []
            if line.kind != .task {
                convertActions.append(UIAction(
                    title: AppStrings.localized("page.toolbar.task"),
                    image: UIImage(systemName: "checkmark.circle")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didSelectKind: .task, for: line, currentText: line.text)
                })
            }
            if line.kind != .heading {
                convertActions.append(UIAction(
                    title: AppStrings.localized("page.toolbar.heading"),
                    image: UIImage(systemName: "textformat.size.larger")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didSelectKind: .heading, for: line, currentText: line.text)
                })
            }
            if line.kind != .text {
                convertActions.append(UIAction(
                    title: AppStrings.localized("page.toolbar.text"),
                    image: UIImage(systemName: "text.alignleft")
                ) { [weak self] _ in
                    guard let self else { return }
                    flushPendingEdits()
                    delegate?.pageEditor(self, didSelectKind: .text, for: line, currentText: line.text)
                })
            }
            sections.append(UIMenu(options: .displayInline, children: convertActions))
            let deleteAction = UIAction(
                title: AppStrings.delete,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                guard let self else { return }
                flushPendingEdits()
                delegate?.pageEditor(self, didRequestRemoveLine: line)
            }
            sections.append(UIMenu(options: .displayInline, children: [deleteAction]))
        }

        return UIMenu(children: sections)
    }

    private func documentTrailingSwipe(at indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard case let .line(lineID) = dataSource.itemIdentifier(for: indexPath),
              let line = displayedLineByID[lineID],
              line.isDraft == false
        else { return nil }

        if line.kind == .task, line.taskInfo?.taskID != nil {
            let remove = UIContextualAction(
                style: .destructive,
                title: AppStrings.localized("page.swipe.remove")
            ) { [weak self] _, _, done in
                guard let self else { done(false); return }
                flushPendingEdits()
                delegate?.pageEditor(self, didRequestRemoveLine: line)
                done(true)
            }
            remove.image = UIImage(systemName: "minus.circle")

            let step = UIContextualAction(
                style: .normal,
                title: AppStrings.localized("page.swipe.step")
            ) { [weak self] _, _, done in
                guard let self else { done(false); return }
                flushPendingEdits()
                delegate?.pageEditor(self, didRequestEditStep: line)
                done(true)
            }
            step.backgroundColor = UIColor.systemBlue
            step.image = UIImage(systemName: "pencil.line")

            let more = UIContextualAction(
                style: .normal,
                title: AppStrings.localized("common.more")
            ) { [weak self] _, sourceView, done in
                guard let self else { done(false); return }
                presentTaskLineActionSheet(for: line, from: sourceView)
                done(true)
            }
            more.backgroundColor = UIColor.systemGray
            more.image = UIImage(systemName: "ellipsis")

            let config = UISwipeActionsConfiguration(actions: [remove, step, more])
            config.performsFirstActionWithFullSwipe = false
            return config
        }

        let delete = UIContextualAction(style: .destructive, title: AppStrings.delete) { [weak self] _, _, done in
            guard let self else { done(false); return }
            flushPendingEdits()
            delegate?.pageEditor(self, didRequestRemoveLine: line)
            done(true)
        }
        delete.image = UIImage(systemName: "trash")
        let config = UISwipeActionsConfiguration(actions: [delete])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    private func presentTaskLineActionSheet(for line: PageEditorLine, from sourceView: UIView) {
        flushPendingEdits()
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        if let task = line.taskInfo, task.isHighlightedNextUp, task.swapCandidates.isEmpty == false {
            sheet.addAction(UIAlertAction(title: AppStrings.localized("page.menu.swapNextUp"), style: .default) { [weak self] _ in
                self?.presentSwapPickerSheet(for: line, candidates: task.swapCandidates, from: sourceView)
            })
        }
        sheet.addAction(UIAlertAction(title: AppStrings.localized("page.menu.editStep"), style: .default) { [weak self] _ in
            guard let self else { return }
            delegate?.pageEditor(self, didRequestEditStep: line)
        })
        sheet.addAction(UIAlertAction(title: AppStrings.localized("page.menu.editEstimate"), style: .default) { [weak self] _ in
            guard let self else { return }
            delegate?.pageEditor(self, didRequestEditEstimate: line)
        })
        sheet.addAction(UIAlertAction(title: AppStrings.localized("page.menu.openTask"), style: .default) { [weak self] _ in
            guard let self else { return }
            delegate?.pageEditor(self, didRequestOpenTask: line)
        })
        sheet.addAction(UIAlertAction(title: AppStrings.localized("page.menu.removeFromToday"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            delegate?.pageEditor(self, didRequestRemoveLine: line)
        })
        sheet.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = sourceView
        sheet.popoverPresentationController?.sourceRect = sourceView.bounds
        present(sheet, animated: true)
    }

    private func presentSwapPickerSheet(
        for line: PageEditorLine,
        candidates: [PageEditorLine.SwapCandidate],
        from sourceView: UIView
    ) {
        let sheet = UIAlertController(
            title: AppStrings.localized("page.menu.swapNextUp"),
            message: nil,
            preferredStyle: .actionSheet
        )
        for candidate in candidates {
            sheet.addAction(UIAlertAction(title: candidate.title, style: .default) { [weak self] _ in
                guard let self else { return }
                delegate?.pageEditor(self, didSwapNextUp: line, with: candidate.lineID)
            })
        }
        sheet.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = sourceView
        sheet.popoverPresentationController?.sourceRect = sourceView.bounds
        present(sheet, animated: true)
    }

    private func supplementarySwipe(
        at indexPath: IndexPath,
        side: KeyPath<ListRow, [RowAction]>
    ) -> UISwipeActionsConfiguration? {
        guard case let .row(rowID) = dataSource.itemIdentifier(for: indexPath),
              let actions = supplementaryRowsByID[rowID]?[keyPath: side].filter(\.isEnabled),
              let first = actions.first
        else { return nil }
        let config = UISwipeActionsConfiguration(actions: actions.map { action in
            let contextual = UIContextualAction(
                style: action.isDestructive ? .destructive : .normal,
                title: action.swipeTitle ?? action.title
            ) { _, _, done in
                action.handler()
                done(false)
            }
            contextual.image = action.symbol.flatMap { UIImage(systemName: $0) }
            if let tint = action.tint { contextual.backgroundColor = tint }
            return contextual
        })
        config.performsFirstActionWithFullSwipe = first.allowsFullSwipe && first.isDestructive == false
        return config
    }

    private func lineAccessibilityActions(for line: PageEditorLine) -> [UIAccessibilityCustomAction] {
        guard line.isDraft == false else { return [] }
        var actions: [UIAccessibilityCustomAction] = []
        if persistedLines.count > 1 {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveUp")) { [weak self] _ in
                self?.movePersistedLine(line.id, by: -1) ?? false
            })
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("list.moveDown")) { [weak self] _ in
                self?.movePersistedLine(line.id, by: 1) ?? false
            })
        }
        if line.kind == .task, line.taskInfo?.taskID != nil {
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("page.menu.editStep")) { [weak self] _ in
                guard let self else { return false }
                delegate?.pageEditor(self, didRequestEditStep: line)
                return true
            })
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("page.menu.openTask")) { [weak self] _ in
                guard let self else { return false }
                delegate?.pageEditor(self, didRequestOpenTask: line)
                return true
            })
            actions.append(UIAccessibilityCustomAction(name: AppStrings.localized("page.menu.removeFromToday")) { [weak self] _ in
                guard let self else { return false }
                delegate?.pageEditor(self, didRequestRemoveLine: line)
                return true
            })
        }
        return actions
    }

    private func movePersistedLine(_ id: UUID, by offset: Int) -> Bool {
        var ids = persistedLines.map(\.id)
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return false }
        ids.swapAt(index, index + offset)
        delegate?.pageEditor(self, didReorderLines: ids)
        return true
    }

    // MARK: - UICollectionViewDelegate

    func collectionView(_: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard case let .row(id) = dataSource.itemIdentifier(for: indexPath) else { return false }
        return supplementaryRowsByID[id]?.onSelect != nil
    }

    func collectionView(_: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        if case let .row(id) = dataSource.itemIdentifier(for: indexPath) {
            supplementaryRowsByID[id]?.onSelect?()
        }
        return false
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let item = dataSource.itemIdentifier(for: indexPath)
        else { return nil }

        switch item {
        case let .line(lineID):
            guard let line = displayedLineByID[lineID], line.isDraft == false else { return nil }
            return UIContextMenuConfiguration(identifier: lineID.uuidString as NSString, previewProvider: nil) { [weak self] _ in
                self?.menuForLine(line)
            }
        case let .row(rowID):
            guard let row = supplementaryRowsByID[rowID], row.contextMenu.isEmpty == false else { return nil }
            return UIContextMenuConfiguration(identifier: rowID as NSString, previewProvider: nil) { [weak self] _ in
                self?.supplementaryRowsByID[rowID].flatMap { RowAction.menu($0.contextMenu) }
            }
        case .blankTail:
            return nil
        }
    }

    func collectionView(
        _: UICollectionView,
        willDisplayContextMenu _: UIContextMenuConfiguration,
        animator _: (any UIContextMenuInteractionAnimating)?
    ) {
        isHoldingUpdates = true
    }

    func collectionView(
        _: UICollectionView,
        willEndContextMenuInteraction _: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        let resume = { [weak self] in
            self?.isHoldingUpdates = false
            self?.applySnapshot(animating: false)
        }
        if let animator { animator.addCompletion(resume) } else { resume() }
    }

    // MARK: - Drag & Drop Reordering

    func collectionView(
        _: UICollectionView,
        itemsForBeginning _: any UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard case let .line(lineID) = dataSource.itemIdentifier(for: indexPath),
              let line = displayedLineByID[lineID],
              line.isDraft == false,
              persistedLines.count > 1
        else { return [] }

        flushPendingEdits()
        view.endEditing(true)
        let provider = NSItemProvider(object: lineID.uuidString as NSString)
        let item = UIDragItem(itemProvider: provider)
        item.localObject = lineID
        return [item]
    }

    func collectionView(
        _: UICollectionView,
        dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil,
              let destinationIndexPath,
              dataSource.sectionIdentifier(for: destinationIndexPath.section) == .document,
              destinationIndexPath.item < persistedLines.count
        else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
        _: UICollectionView,
        performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
        guard let item = coordinator.items.first,
              let draggedID = item.dragItem.localObject as? UUID,
              let sourceIndex = persistedLines.firstIndex(where: { $0.id == draggedID })
        else { return }

        let targetIndex: Int = if let dest = coordinator.destinationIndexPath,
                                  dataSource.sectionIdentifier(for: dest.section) == .document
        {
            min(max(dest.item, 0), max(0, persistedLines.count - 1))
        } else {
            persistedLines.count - 1
        }
        guard sourceIndex != targetIndex else { return }

        var ids = persistedLines.map(\.id)
        let moved = ids.remove(at: sourceIndex)
        ids.insert(moved, at: targetIndex)
        UISelectionFeedbackGenerator().selectionChanged()
        delegate?.pageEditor(self, didReorderLines: ids)
    }
}

private final class PageSupplementaryRowCell: UICollectionViewListCell {
    let icon = IconView()

    private(set) lazy var menuButton: UIButton = {
        let button = UIButton(configuration: .plain())
        button.configuration?.image = UIImage(systemName: "ellipsis")
        button.configuration?.baseForegroundColor = .secondaryLabel
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = AppStrings.localized("common.more")
        button.toolTip = button.accessibilityLabel
        button.maximumContentSizeCategory = IconView.maximumContentSizeCategory
        button.frame.size = CGSize(width: Theme.minimumTarget, height: Theme.minimumTarget)
        return button
    }()

    var shownRowID: String?
}
