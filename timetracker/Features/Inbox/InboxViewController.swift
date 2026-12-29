import SnapKit
import UIKit

/// The Inbox: a capture field, the open items in the user's order and the
/// completed ones behind a disclosure.
final class InboxViewController: ListViewController {
    private let context: SceneContext
    private var showsCompleted = false
    /// Outlives the capture cell, which is reused when it scrolls away.
    private var captureDraft = ""
    /// Where the last filed item went. It says so in the item's place until the
    /// page is left, so that no other row moves.
    private var filed: (title: String, outcome: InboxManualRouteOutcome, previousItemIDs: [UUID])?

    private var store: TimeTrackerStore {
        context.store
    }

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.inbox
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveTypedTitle), name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    /// The app may not come back to end the editing.
    @objc private func saveTypedTitle() {
        for cell in collectionView.visibleCells { cell.firstDescendant(ChecklistRowView.self)?.saveTypedTitle() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard filed != nil else { return }
        filed = nil
        reload()
    }

    override func makeSections() -> [ListSection] {
        let open = store.openInboxItems
        let completed = store.completedInboxItems
        var sections = [ListSection(id: "capture", rows: [captureRow])]
        var rows = open.map(row)
        if let filed, let task = store.task(for: filed.outcome.taskID) {
            // Below the nearest item above it that is still open.
            let previous = filed.previousItemIDs.reversed().lazy
                .compactMap { id in open.firstIndex { $0.id == id } }.first
            rows.insert(filedRow(filed.title, in: task, isNew: filed.outcome.isNewTask), at: previous.map { $0 + 1 } ?? 0)
        }
        if rows.isEmpty == false {
            sections.append(ListSection(id: "open", rows: rows, onReorder: { [weak self] in self?.reorder($0) }))
        } else if completed.isEmpty {
            sections.append(ListSection(id: "empty", rows: [.text(
                id: "empty",
                title: AppStrings.localized("inbox.empty"),
                subtitle: AppStrings.localized("inbox.empty.description"),
                symbol: "tray"
            )]))
        }
        if completed.isEmpty == false {
            sections.append(ListSection(
                id: "completed",
                headerConfiguration: DisclosureHeaderView.configuration(
                    title: String.localizedStringWithFormat(
                        AppStrings.localized("inbox.completed.countFormat"), completed.count
                    ),
                    isExpanded: showsCompleted,
                    identifier: "inbox.completed.disclosure"
                ) { [weak self] in
                    self?.showsCompleted.toggle()
                    self?.reload()
                },
                rows: showsCompleted ? completed.map(row) : []
            ))
        }
        return sections
    }

    private func filedRow(_ title: String, in task: TaskNode, isNew: Bool) -> ListRow {
        var row = ListRow.text(
            id: "filed",
            title: String(
                format: AppStrings.localized(isNew ? "inbox.filed.taskFormat" : "inbox.filed.checklistFormat"), task.title
            ),
            subtitle: isNew ? store.parentPath(for: task) ?? store.effectiveCategory(for: task)?.title : title,
            symbol: "checkmark.circle",
            showsDisclosure: true
        ) { [store] in store.openTaskDetail(task.id, in: .inbox) }
        row.isReorderable = false
        return row
    }

    /// Files an item and says in its place where it went.
    @discardableResult
    private func file(_ itemID: UUID, by command: () throws -> InboxManualRouteOutcome) -> Bool {
        let title = store.openInboxItems.first { $0.id == itemID }?.title ?? ""
        let previous = store.openInboxItems.prefix { $0.id != itemID }.map(\.id)
        guard let outcome = context.feedbackRouter.perform(command) else { return false }
        filed = (title, outcome, previous)
        reload()
        return true
    }

    private var captureRow: ListRow {
        ListRow(id: "capture", content: "capture", configuration: { [weak self, context] _ in
            ViewConfiguration<InboxCaptureView>(
                insets: .init(top: 0, leading: 16, bottom: 0, trailing: 16), make: { InboxCaptureView() }
            ) { view in
                view.draft = self?.captureDraft ?? ""
                view.onType = { self?.captureDraft = $0 }
                view.onSubmit = { title in
                    context.feedbackRouter.perform { try context.store.addInboxItem(title: title) } ?? false
                }
            }
        })
    }

    // MARK: - Items

    private func row(_ item: InboxItem) -> ListRow {
        let id = "item.\(item.id.uuidString)"
        let subtitle = contextSubtitle(for: item)
        let content = ChecklistRowView.Content(
            id: item.id,
            title: item.title,
            subtitle: subtitle,
            isCompleted: item.isCompleted,
            placeholder: AppStrings.localized("inbox.itemPlaceholder"),
            identifierPrefix: "inbox.item",
            onRename: { [context] title in
                context.feedbackRouter.perform { try context.store.updateInboxItemTitle(item, title: title) }
            },
            onToggle: { [weak self] in self?.toggle(item) }
        )
        let menu = menuActions(for: item)
        var row = ListRow(
            id: id,
            content: [item.clientMutationID, item.title, item.isCompleted, subtitle, menu.map(\.title)] as [AnyHashable?],
            configuration: { _ in
                ViewConfiguration<ChecklistRowView>(
                    insets: .init(top: 2, leading: 6, bottom: 2, trailing: 6),
                    make: {
                        let row = ChecklistRowView()
                        let menuButton = UIButton(configuration: .bare)
                        menuButton.configuration?.image = UIImage(systemName: "ellipsis")
                        menuButton.configuration?.baseForegroundColor = .secondaryLabel
                        menuButton.showsMenuAsPrimaryAction = true
                        menuButton.accessibilityLabel = AppStrings.localized("common.more")
                        menuButton.toolTip = menuButton.accessibilityLabel
                        menuButton.maximumContentSizeCategory = IconView.maximumContentSizeCategory
                        menuButton.snp.makeConstraints { $0.size.equalTo(Theme.minimumTarget) }
                        row.trailing.addArrangedSubview(menuButton)
                        return row
                    },
                    update: { row in
                        row.configure(content)
                        let button = row.trailing.arrangedSubviews.first as? UIButton
                        button?.menu = RowAction.menu(menu)
                    }
                )
            },
            onSelect: { [weak self] in
                self?.cell(forRow: id)?.firstDescendant(ChecklistRowView.self)?.beginEditing()
            }
        )
        row.trailingSwipe = [RowAction(
            title: AppStrings.delete, symbol: "trash", isDestructive: true, allowsFullSwipe: false
        ) { [weak self] in self?.confirmDelete(item) }]
        // A pointer cannot swipe, so the menu offers these as well.
        row.menu = menu
        return row
    }

    private func contextSubtitle(for item: InboxItem) -> String {
        let time = Calendar.current.isDateInToday(item.createdAt)
            ? TimeDisplayFormatter.hourMinute(item.createdAt)
            : TimeDisplayFormatter.monthDayHourMinute(item.createdAt)
        guard let trackedTaskID = item.trackedTaskID else { return time }
        let taskTitle = store.taskDisplay(for: trackedTaskID).title
        let context = String(format: AppStrings.localized("inbox.context.whileTrackingFormat"), taskTitle)
        return "\(time) · \(context)"
    }

    private func menuActions(for item: InboxItem) -> [RowAction] {
        var actions = [RowAction(
            title: AppStrings.localized(item.isCompleted ? "inbox.markOpen" : "inbox.markCompleted"),
            symbol: item.isCompleted ? "circle" : "checkmark.circle"
        ) { [weak self] in self?.toggle(item) }]
        if item.isCompleted == false {
            actions.append(RowAction(
                title: AppStrings.localized("inbox.route.categoryTask"),
                symbol: "square.grid.2x2"
            ) { [weak self] in self?.chooseCategory(for: item) })
        }
        // These need a task to choose.
        if item.isCompleted == false, store.visibleTaskIDs.isEmpty == false {
            actions += [
                RowAction(
                    title: AppStrings.localized("inbox.route.childTask"),
                    symbol: "arrow.turn.down.right"
                ) { [weak self] in
                    self?.chooseTask(for: item, context: .inboxChildTaskParent) { .childTask(parentTaskID: $0) }
                },
                RowAction(
                    title: AppStrings.localized("inbox.route.checklistItem"),
                    symbol: "checklist"
                ) { [weak self] in
                    self?.chooseTask(for: item, context: .inboxChecklistTarget) { .checklist(taskID: $0) }
                },
            ]
        }
        actions.append(RowAction(title: AppStrings.delete, symbol: "trash", isDestructive: true) { [weak self] in
            self?.confirmDelete(item)
        })
        return actions
    }

    // MARK: - Commands

    private func toggle(_ item: InboxItem) {
        // Otherwise the item would vanish into the closed section.
        if item.isCompleted == false { showsCompleted = true }
        context.feedbackRouter.perform { try store.toggleInboxItem(item) }
    }

    private func reorder(_ rowIDs: [String]) {
        func itemIDs(_ rowIDs: some Sequence<String>) -> [UUID] {
            rowIDs.compactMap { UUID(uuidString: String($0.dropFirst("item.".count))) }
        }
        // The note stays where the drop left it.
        if let note = rowIDs.firstIndex(of: "filed") { filed?.previousItemIDs = itemIDs(rowIDs[..<note]) }
        context.feedbackRouter.perform { try store.reorderInboxItems(itemIDs(rowIDs)) }
    }

    private func confirmDelete(_ item: InboxItem) {
        view.endEditing(true)
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), item.title),
            message: AppStrings.localized("inbox.delete.confirm.message"),
            actionTitle: AppStrings.delete
        ) { [context] in
            context.feedbackRouter.perform { try context.store.deleteInboxItem(item) }
        }
    }

    /// The baseline is taken before the picker opens, so an item changed
    /// meanwhile is not moved.
    private func routeBaseline(for item: InboxItem) -> InboxManualRouteBaseline? {
        // Saves a title still being typed first.
        view.endEditing(true)
        return store.openInboxItems.first { $0.id == item.id }.map(InboxManualRouteBaseline.init)
    }

    private func chooseTask(
        for item: InboxItem,
        context pickerContext: TaskHierarchyPickerSelectionContext,
        destination: @escaping (UUID) -> InboxManualRouteDestination
    ) {
        guard let baseline = routeBaseline(for: item) else { return }
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil, context: pickerContext
        ) { [weak self] in
            self?.route(baseline, to: destination($0)) ?? false
        }
    }

    private func chooseCategory(for item: InboxItem) {
        guard let baseline = routeBaseline(for: item) else { return }
        context.presentationRouter.present(.taskCategoryPicker { [weak self] in
            self?.route(baseline, to: $0.map { .category(categoryID: $0) }) ?? false
        })
    }

    private func route(_ baseline: InboxManualRouteBaseline, to destination: InboxManualRouteDestination?) -> Bool {
        file(baseline.itemID) { try store.routeInboxItem(baseline: baseline, destination: destination) }
    }
}
