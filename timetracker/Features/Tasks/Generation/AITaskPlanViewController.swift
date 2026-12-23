import SnapKit
import UIKit

/// Has the model propose changes to the whole workspace and shows them for
/// review. Nothing is saved until the user applies the plan.
final class AITaskPlanViewController: EditorViewController {
    private enum Disclosure: String {
        case reasoning, rawOutput
    }

    private let context: SceneContext
    private let model: AITaskPlanGenerationModel
    private let onConfigureAI: () -> Void
    private var request = ""
    private var expanded: Set<Disclosure> = []

    private let progressSpinner = UIActivityIndicatorView(style: .medium)
    private let applySpinner = UIActivityIndicatorView(style: .medium)
    private lazy var applyingItem = UIBarButtonItem(customView: applySpinner)
    private lazy var generateItem = confirmItem("generate") { [weak self] in self?.generate() }
    private lazy var applyItem = confirmItem("apply") { [weak self] in self?.confirmApply() }

    init(context: SceneContext, model: AITaskPlanGenerationModel, onConfigureAI: @escaping () -> Void) {
        self.context = context
        self.model = model
        self.onConfigureAI = onConfigureAI
        super.init()
        title = AppStrings.localized("aiTaskPlan.title")
    }

    isolated deinit {
        model.cancel()
    }

    override var identifierPrefix: String? {
        "aiTaskPlan"
    }

    override var hasUnsavedChanges: Bool {
        request.isEmpty == false || model.reviewDraft != nil
    }

    private var isConfigured: Bool {
        context.store.preferences.isLLMConfigured
    }

    private var canGenerate: Bool {
        model.isGenerating == false && request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "aiTaskPlan.sheet"
        progressSpinner.startAnimating()
        applySpinner.startAnimating()
        if isConfigured {
            Task { [model] in await model.loadDisclosureCounts() }
        }
    }

    override func updateProperties() {
        super.updateProperties()
        navigationItem.leftBarButtonItem?.isEnabled = model.isApplying == false
        generateItem.isEnabled = canGenerate
        if let plan = model.reviewDraft?.plan {
            applyItem.isEnabled = plan.mutationCount > 0
            applyItem.accessibilityLabel = Self.count("aiTaskPlan.applyFormat", plan.mutationCount)
            navigationItem.rightBarButtonItem = model.isApplying ? applyingItem : applyItem
        } else {
            navigationItem.rightBarButtonItem = isConfigured ? generateItem : nil
        }
    }

    override func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
        guard model.isApplying == false else { return }
        super.presentationControllerDidAttemptToDismiss(controller)
    }

    private func confirmItem(_ name: String, action: @escaping () -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(
            title: AppStrings.localized("aiTaskPlan.\(name)"),
            primaryAction: UIAction { _ in action() }
        )
        item.style = .prominent
        item.accessibilityIdentifier = "aiTaskPlan.\(name)"
        return item
    }

    private static func count(_ key: String, _ count: Int) -> String {
        String.localizedStringWithFormat(AppStrings.localized(key), Int64(count))
    }

    // MARK: - Commands

    private func generate() {
        view.endEditing(true)
        showResult(of: model.generate(request: request))
    }

    private func confirmApply() {
        guard let draft = model.reviewDraft else { return }
        guard draft.plan.hasDestructiveOperations else { return apply(draft) }
        confirm(
            title: AppStrings.localized("aiTaskPlan.destructive.title"),
            message: AppStrings.localized("aiTaskPlan.destructive.message"),
            actionTitle: Self.count("aiTaskPlan.destructive.applyFormat", draft.plan.mutationCount),
            actionIdentifier: "aiTaskPlan.destructive.confirm",
            cancelIdentifier: "aiTaskPlan.destructive.cancel"
        ) { [weak self] in
            self?.apply(draft)
        }
    }

    private func apply(_ draft: AITaskWorkspaceReviewDraft) {
        showResult(of: model.apply(draft, using: { [store = context.store] draft in
            let result = await store.applyAITaskWorkspaceReview(draft)
            if case let .applied(firstCreatedRootTaskID: taskID?) = result { store.openTaskDetail(taskID) }
            return result
        }, onApplied: { [weak self] in
            self?.dismiss(animated: true)
        }))
    }

    /// The list may be scrolled away from where the plan or an error appears.
    private func showResult(of task: Task<Void, Never>?) {
        Task { [weak self] in
            await task?.value
            guard let self, model.phase == .idle else { return }
            updatePropertiesIfNeeded()
            if model.errorMessage != nil { scrollToRow("error") }
            UIAccessibility.post(notification: .screenChanged, argument: cell(forRow: "error"))
        }
    }

    // MARK: - Request

    override func makeSections() -> [ListSection] {
        if let plan = model.reviewDraft?.plan { return reviewSections(plan) }
        guard isConfigured else { return [configurationSection] }
        return [requestSection, progressSection, errorSection(canRetry: true), privacySection].compactMap(\.self)
    }

    private var configurationSection: ListSection {
        ListSection(id: "configuration", rows: [
            .detail(id: "configurationRequired", DetailRow(
                icon: .init(symbol: "sparkles", tint: .systemPurple, style: .plain),
                title: AppStrings.localized("aiTaskPlan.configurationRequired.title"),
                lines: [.body(AppStrings.localized("aiTaskPlan.configurationRequired.message"))]
            )),
            .button(
                id: "configureAI",
                title: AppStrings.localized("aiTaskPlan.configureAI"),
                symbol: "slider.horizontal.3",
                identifier: "aiTaskPlan.configureAI",
                action: onConfigureAI
            ),
        ])
    }

    private var requestSection: ListSection {
        ListSection(
            id: "request",
            header: AppStrings.localized("aiTaskPlan.request.header"),
            footer: AppStrings.localized("aiTaskPlan.request.footer"),
            rows: [.textView(
                id: "request",
                text: request,
                minimumHeight: 150,
                isEnabled: model.isGenerating == false,
                identifier: "aiTaskPlan.request",
                accessibilityLabel: AppStrings.localized("aiTaskPlan.request.label")
            ) { [weak self] text in
                self?.request = text
                self?.reload()
            }]
        )
    }

    private var progressSection: ListSection? {
        guard model.isGenerating else { return nil }
        let tokens = model.progress.map { Self.count("aiTaskPlan.generating.tokens", $0.displayedOutputTokens) }
        return ListSection(id: "progress", rows: [
            .detail(
                id: "generating",
                DetailRow(
                    title: AppStrings.localized("aiTaskPlan.generating.workspace"),
                    lines: [tokens].compactMap(\.self).map { .caption($0) }
                ),
                accessory: .customView(configuration: .init(customView: progressSpinner, placement: .leading())),
                identifier: "aiTaskPlan.generating"
            ),
            .button(
                id: "stopGenerating",
                title: AppStrings.localized("aiTaskPlan.stopGenerating"),
                symbol: "stop.fill",
                identifier: "aiTaskPlan.stopGenerating"
            ) { [weak self] in
                self?.model.stop()
            },
        ])
    }

    private func errorSection(canRetry: Bool, footer: String? = nil) -> ListSection? {
        guard let message = model.errorMessage else { return nil }
        var rows = [ListRow.message(id: "error", text: message, identifier: "aiTaskPlan.error")]
        if canRetry {
            rows.append(.button(
                id: "retry",
                title: AppStrings.localized("aiTaskPlan.retry"),
                symbol: "arrow.clockwise",
                isEnabled: canGenerate,
                identifier: "aiTaskPlan.retry"
            ) { [weak self] in
                self?.generate()
            })
        }
        return ListSection(id: "error", footer: footer, rows: rows)
    }

    private var privacySection: ListSection {
        let counts = model.disclosedCounts.map {
            String.localizedStringWithFormat(
                AppStrings.localized("aiTaskPlan.privacy.countsFormat"),
                Int64($0.categoryCount), Int64($0.taskCount), Int64($0.checklistCount)
            )
        }
        return ListSection(
            id: "privacy",
            footer: AppStrings.localized("aiTaskPlan.privacy.footer"),
            rows: [
                .detail(id: "privacy", DetailRow(
                    icon: .init(symbol: "network", tint: .systemPurple, style: .plain),
                    title: AppStrings.localized("aiTaskPlan.privacy.title"),
                    lines: [.body(counts ?? AppStrings.localized("aiTaskPlan.privacy.loading"))]
                ), identifier: "aiTaskPlan.privacy"),
                .detail(id: "excluded", DetailRow(
                    icon: .init(symbol: "lock.shield", tint: .systemGreen, style: .plain),
                    title: AppStrings.localized("aiTaskPlan.privacy.excluded")
                )),
            ]
        )
    }

    // MARK: - Review

    private func reviewSections(_ plan: LLMTaskWorkspacePlan) -> [ListSection] {
        let error = errorSection(
            canRetry: false, footer: AppStrings.localized("aiTaskPlan.error.previewPreserved")
        )
        return [
            error,
            summarySection(plan),
            changesSection(plan),
            plan.reasoningContent.map { reasoning in
                disclosureSection(.reasoning, row: .markdown(
                    id: "reasoning.content", text: reasoning, identifier: "aiTaskPlan.reasoning.content"
                ))
            },
            plan.rawResponseContent.map { output in
                disclosureSection(.rawOutput, row: Self.rawOutputRow(output))
            },
        ].compactMap(\.self)
    }

    private func summarySection(_ plan: LLMTaskWorkspacePlan) -> ListSection {
        ListSection(
            id: "summary",
            footer: AppStrings.localized("aiTaskPlan.preview.workspaceFooter"),
            rows: [
                .detail(id: "changeSummary", DetailRow(
                    icon: .init(symbol: "checklist.checked", tint: .systemPurple, style: .plain),
                    title: AppStrings.localized("aiTaskPlan.preview.workspaceNotice"),
                    lines: [.body(plan.localizedSummary)]
                ), identifier: "aiTaskPlan.changeSummary"),
                .button(
                    id: "editRequest",
                    title: AppStrings.localized("aiTaskPlan.editRequest"),
                    symbol: "arrow.backward",
                    isEnabled: model.isApplying == false,
                    identifier: "aiTaskPlan.editRequest"
                ) { [weak self] in
                    self?.confirmDiscard { self?.model.discardReview() }
                },
            ]
        )
    }

    private func changesSection(_ plan: LLMTaskWorkspacePlan) -> ListSection {
        var rows = plan.changes.enumerated().map { index, change in
            var row = ListRow.detail(
                id: "operation.\(index)", change.row, identifier: "aiTaskPlan.operation.\(index)"
            )
            // Two attributed lines with the same symbol are never equal.
            row.content = change
            return row
        }
        if plan.mutationCount == 0 {
            rows.append(.detail(id: "noChanges", DetailRow(
                icon: .init(symbol: "checkmark.circle", tint: .secondaryLabel, style: .plain),
                title: AppStrings.localized("aiTaskPlan.noChanges.title"),
                lines: [.body(AppStrings.localized("aiTaskPlan.noChanges.message"))]
            ), identifier: "aiTaskPlan.noChanges"))
        }
        return ListSection(id: "changes", header: AppStrings.localized("aiTaskPlan.changes.header"), rows: rows)
    }

    private func disclosureSection(_ disclosure: Disclosure, row: ListRow) -> ListSection {
        let isExpanded = expanded.contains(disclosure)
        return ListSection(
            id: disclosure.rawValue,
            headerConfiguration: DisclosureHeaderView.configuration(
                title: AppStrings.localized("aiTaskPlan.\(disclosure.rawValue).title"),
                isExpanded: isExpanded,
                identifier: "aiTaskPlan.\(disclosure.rawValue)"
            ) { [weak self] in
                self?.expanded.formSymmetricDifference([disclosure])
                self?.reload()
            },
            rows: isExpanded ? [row] : []
        )
    }

    /// Scrolls inside the row, since the output of a long run is far taller
    /// than a cell can be.
    private static func rawOutputRow(_ output: String) -> ListRow {
        ListRow(id: "rawOutput.content", content: output, configuration: { _ in
            ViewConfiguration<UITextView>(make: {
                let view = UITextView()
                view.isEditable = false
                view.backgroundColor = .clear
                view.textContainer.lineFragmentPadding = 0
                view.textColor = .secondaryLabel
                view.font = UIFontMetrics(forTextStyle: .caption1)
                    .scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
                view.adjustsFontForContentSizeCategory = true
                view.accessibilityIdentifier = "aiTaskPlan.rawOutput.content"
                view.snp.makeConstraints { $0.height.equalTo(320) }
                return view
            }, update: { $0.text = output })
        })
    }
}
