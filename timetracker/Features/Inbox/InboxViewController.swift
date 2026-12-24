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
    private var filed: (outcome: InboxManualRouteOutcome, index: Int)?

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
        collectionView.accessibilityIdentifier = "inbox.view"
        NotificationCenter.default.addObserver(
            self, selector: #selector(saveTypedTitle), name: UIApplication.willResignActiveNotification, object: nil
        )
    }

    /// The app may not come back to end the editing.
    @objc private func saveTypedTitle() {
        for cell in collectionView.visibleCells { cell.firstDescendant(InboxItemView.self)?.row.saveTypedTitle() }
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
            rows.insert(filedRow(task, isNew: filed.outcome.isNewTask), at: min(filed.index, rows.count))
        }
        if rows.isEmpty == false {
            sections.append(ListSection(id: "open", rows: rows, onReorder: { [weak self] in self?.reorder($0) }))
        } else if completed.isEmpty {
            sections.append(ListSection(id: "empty", rows: [.text(
                id: "empty",
                title: AppStrings.localized("inbox.empty"),
                subtitle: AppStrings.localized("inbox.empty.description"),
                symbol: "tray",
                titleColor: .secondaryLabel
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

    private func filedRow(_ task: TaskNode, isNew: Bool) -> ListRow {
        var row = ListRow.text(
            id: "filed",
            title: String(
                format: AppStrings.localized(isNew ? "inbox.filed.taskFormat" : "inbox.filed.checklistFormat"), task.title
            ),
            symbol: "checkmark.circle",
            showsDisclosure: true,
            identifier: "inbox.filed"
        ) { [store] in store.openTaskDetail(task.id, in: .inbox) }
        row.isReorderable = false
        return row
    }

    /// Says where an item went; nil when it could not be filed.
    private func show(_ outcome: InboxManualRouteOutcome?, at index: Int?) {
        guard let outcome else { return }
        filed = (outcome, index ?? 0)
        reload()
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
        let ready = item.isCompleted ? nil : store.inboxSuggestion(for: item)
        let destination = ready.map(store.inboxSuggestionDestinationPresentation)
        let suggestion = suggestion(for: item, ready: ready, destination: destination)
        // Taken now, so only what the row shows can be applied.
        let baseline = ready.map { InboxSuggestionApplyBaseline(item: item, suggestion: $0) }
        let apply = { [weak self] in
            guard let self, let baseline else { return }
            // Saves a title still being typed. The suggestion was not made for
            // a new one, so it goes instead of being applied.
            let revisionID = item.suggestionRevisionID
            view.endEditing(true)
            guard store.openInboxItems.first(where: { $0.id == item.id })?.suggestionRevisionID == revisionID
            else { return }
            let index = store.openInboxItems.firstIndex { $0.id == item.id }
            show(context.feedbackRouter.perform { try self.store.applyInboxSuggestion(baseline: baseline) }, at: index)
        }
        let dismiss = { [weak self] in
            guard let self else { return }
            // Automatic suggestions would ask again at the next refresh.
            if case .failed = suggestion, store.canAutoSuggestLLMSuggestions == false {
                store.clearInboxSuggestionFailure(item)
            } else {
                context.feedbackRouter.perform { try self.store.discardInboxSuggestion(item) }
            }
        }
        let actions = InboxItemView.Actions(
            applyIdentifier: "inbox.suggestion.apply.\(destination?.automationIdentifier ?? "")",
            apply: apply,
            retry: { [store] in store.retryInboxSuggestion(item) },
            dismiss: dismiss
        )
        let content = ChecklistRowView.Content(
            id: item.id,
            title: item.title,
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
            content: [item.clientMutationID, item.title, item.isCompleted, suggestion, ready?.clientMutationID]
                as [AnyHashable?],
            configuration: { _ in
                ViewConfiguration<InboxItemView>(
                    insets: .init(top: 2, leading: 6, bottom: 2, trailing: 6), make: { InboxItemView() }
                ) { $0.configure(content, menu: RowAction.menu(menu), suggestion: suggestion, actions: actions) }
            },
            onSelect: { [weak self] in
                self?.cell(forRow: id)?.firstDescendant(InboxItemView.self)?.row.beginEditing()
            }
        )
        if let destination, destination.isAvailable {
            row.leadingSwipe = [RowAction(
                title: destination.applyTitle, symbol: "checkmark", tint: .tintColor, handler: apply
            )]
        }
        row.trailingSwipe = [RowAction(
            title: AppStrings.delete, symbol: "trash", isDestructive: true, allowsFullSwipe: false
        ) { [weak self] in self?.confirmDelete(item) }]
        // A pointer cannot swipe, so the menu offers these as well.
        row.menu = row.leadingSwipe + menu
        if suggestion != nil {
            let discard = RowAction(
                title: AppStrings.localized("inbox.suggestion.discard"),
                swipeTitle: AppStrings.localized("common.dismiss"),
                symbol: "xmark",
                tint: .systemGray,
                handler: dismiss
            )
            row.trailingSwipe.append(discard)
            row.menu.insert(discard, at: row.leadingSwipe.count)
        }
        return row
    }

    private func suggestion(
        for item: InboxItem,
        ready: InboxSuggestion?,
        destination: InboxSuggestionDestinationPresentation?
    ) -> InboxItemView.Suggestion? {
        if item.isCompleted { return nil }
        if store.inboxSuggestionInFlightIDs.contains(item.id) { return .generating }
        if let message = store.inboxSuggestionFailureMessage(for: item) { return .failed(message) }
        guard let ready, let destination else { return nil }
        return .ready(
            summary: destination.summary,
            symbol: ChecklistVisualSanitizer.sanitizedIcon(ready.iconName),
            colorHex: ChecklistVisualSanitizer.sanitizedColor(ready.colorHex),
            applyTitle: destination.applyTitle,
            isAvailable: destination.isAvailable
        )
    }

    private func menuActions(for item: InboxItem) -> [RowAction] {
        let id = item.id.uuidString
        var actions = [RowAction(
            title: AppStrings.localized(item.isCompleted ? "inbox.markOpen" : "inbox.markCompleted"),
            symbol: item.isCompleted ? "circle" : "checkmark.circle"
        ) { [weak self] in self?.toggle(item) }]
        if item.isCompleted == false {
            actions += [
                RowAction(
                    title: AppStrings.localized("inbox.route.childTask"),
                    symbol: "arrow.turn.down.right",
                    identifier: "inbox.route.childTask.\(id)"
                ) { [weak self] in
                    self?.chooseTask(for: item, context: .inboxChildTaskParent) { .childTask(parentTaskID: $0) }
                },
                RowAction(
                    title: AppStrings.localized("inbox.route.categoryTask"),
                    symbol: "square.grid.2x2",
                    identifier: "inbox.route.categoryTask.\(id)"
                ) { [weak self] in self?.chooseCategory(for: item) },
                RowAction(
                    title: AppStrings.localized("inbox.route.checklistItem"),
                    symbol: "checklist",
                    identifier: "inbox.route.checklistItem.\(id)"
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
        let ids = rowIDs.compactMap { UUID(uuidString: String($0.dropFirst("item.".count))) }
        context.feedbackRouter.perform { try store.reorderInboxItems(ids) }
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
        ) { [weak self, context] in
            let index = context.store.openInboxItems.firstIndex { $0.id == baseline.itemID }
            let outcome = Self.route(baseline, to: destination($0), in: context)
            self?.show(outcome, at: index)
            return outcome != nil
        }
    }

    private func chooseCategory(for item: InboxItem) {
        guard let baseline = routeBaseline(for: item) else { return }
        context.presentationRouter.present(.taskCategoryPicker { [weak self, context] in
            let index = context.store.openInboxItems.firstIndex { $0.id == baseline.itemID }
            let outcome = Self.route(baseline, to: .category(categoryID: $0), in: context)
            self?.show(outcome, at: index)
            return outcome != nil
        })
    }

    /// Without the page, which a new window size replaces below the picker.
    private static func route(
        _ baseline: InboxManualRouteBaseline,
        to destination: InboxManualRouteDestination,
        in context: SceneContext
    ) -> InboxManualRouteOutcome? {
        context.feedbackRouter.perform {
            try context.store.routeInboxItem(baseline: baseline, destination: destination)
        }
    }
}
