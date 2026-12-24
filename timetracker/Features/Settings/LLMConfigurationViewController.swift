import UIKit

/// Edits the AI endpoint, key and model. The models come from a connection
/// test, and a changed endpoint or key needs a new one.
final class LLMConfigurationViewController: EditorViewController {
    private let context: SceneContext
    private let initialDraft: LLMConfigurationDraft
    private var draft: LLMConfigurationDraft
    private var testResult: (message: String, isSuccess: Bool)?
    private var testTask: Task<Void, Never>?

    init(context: SceneContext, draft: LLMConfigurationDraft) {
        self.context = context
        initialDraft = draft.normalized
        self.draft = initialDraft
        super.init()
        title = AppStrings.localized("settings.llm.configure")
    }

    isolated deinit {
        testTask?.cancel()
    }

    override var hasUnsavedChanges: Bool {
        draft.normalized != initialDraft
    }

    override var canSave: Bool {
        draft.canSave
    }

    override func save() {
        let configuration = draft.normalized
        let saved: Void? = context.feedbackRouter.perform {
            try context.store.setLLMConfiguration(
                endpoint: configuration.endpoint,
                apiKey: configuration.apiKey,
                selectedModel: configuration.selectedModel,
                availableModelIDs: configuration.availableModels,
                reasoningEffort: configuration.reasoningEffort
            )
        }
        if saved != nil { dismiss(animated: true) }
    }

    override func makeSections() -> [ListSection] {
        [
            ListSection(
                id: "connection",
                header: AppStrings.localized("settings.llm.connection"),
                footer: AppStrings.localized("settings.llm.connectionFooter"),
                rows: connectionRows
            ),
            ListSection(
                id: "model",
                header: AppStrings.localized("settings.llm.model"),
                footer: AppStrings.localized("settings.llm.modelFooter"),
                rows: [modelRow]
            ),
            ListSection(
                id: "reasoningEffort",
                footer: AppStrings.localized("settings.llm.reasoningEffort.footer"),
                rows: [.picker(
                    id: "reasoningEffort",
                    title: AppStrings.localized("settings.llm.reasoningEffort"),
                    options: LLMReasoningEffort.allCases.map {
                        ($0, AppStrings.localized($0.localizationKey))
                    },
                    selection: draft.reasoningEffort,
                    identifier: "settings.llm.reasoningEffort"
                ) { [weak self] effort in
                    self?.draft.reasoningEffort = effort
                    self?.reload()
                }]
            ),
        ]
    }

    private var connectionRows: [ListRow] {
        let isTesting = testTask != nil
        let hasCredentials = LLMClient.isValidEndpoint(draft.endpoint)
            && draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        var test = ListRow.button(
            id: "test",
            title: AppStrings.localized("settings.llm.testConnection"),
            isEnabled: isTesting == false && hasCredentials
        ) { [weak self] in
            self?.testConnection()
        }
        if isTesting {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            test.accessories = [.customView(configuration: .init(customView: spinner, placement: .trailing()))]
        }
        test.content = [test.content, isTesting] as [AnyHashable?]
        var rows = [
            credentialRow("settings.llm.endpoint", \.endpoint, placeholder: "https://api.openai.com/v1") {
                $0.keyboardType = .URL
            },
            credentialRow(
                "settings.llm.apiKey",
                \.apiKey,
                placeholder: AppStrings.localized("common.required"),
                isSecure: true
            ),
            test,
        ]
        if let testResult {
            rows.append(.message(
                id: "testResult",
                text: testResult.message,
                symbol: testResult.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                color: testResult.isSuccess ? .systemGreen : .systemRed
            ))
        }
        return rows
    }

    private func credentialRow(
        _ titleKey: String,
        _ value: WritableKeyPath<LLMConfigurationDraft, String>,
        placeholder: String,
        isSecure: Bool = false,
        configure: @escaping (UITextField) -> Void = { _ in }
    ) -> ListRow {
        .textField(
            id: titleKey,
            title: AppStrings.localized(titleKey),
            text: draft[keyPath: value],
            placeholder: placeholder,
            isSecure: isSecure,
            configure: { field in
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
                field.textAlignment = .right
                configure(field)
            },
            onChange: { [weak self] text in
                self?.draft[keyPath: value] = text
                self?.credentialsChanged()
            }
        )
    }

    private var modelRow: ListRow {
        guard draft.availableModels.isEmpty == false else {
            return .text(
                id: "noModels",
                title: AppStrings.localized("settings.llm.noModels"),
                subtitle: AppStrings.localized("settings.llm.testToLoadModels")
            )
        }
        return .picker(
            id: "model",
            title: AppStrings.localized("settings.llm.model"),
            options: draft.availableModels.map { ($0, $0) },
            selection: draft.selectedModel
        ) { [weak self] model in
            self?.draft.selectedModel = model
            self?.reload()
        }
    }

    private func credentialsChanged() {
        testTask?.cancel()
        testTask = nil
        testResult = nil
        let isUnchanged = draft.credentialFingerprint == initialDraft.credentialFingerprint
        draft.availableModels = isUnchanged ? initialDraft.availableModels : []
        draft.selectedModel = isUnchanged ? initialDraft.selectedModel : ""
        reload()
    }

    private func testConnection() {
        testResult = nil
        let (endpoint, apiKey) = (draft.endpoint, draft.apiKey)
        testTask = Task { [weak self] in
            let result: Result<[String], any Error>
            do {
                result = try await .success(LLMClient.modelIDs(endpoint: endpoint, apiKey: apiKey))
            } catch {
                result = .failure(error)
            }
            // A changed credential cancels the test, so its answer is dropped.
            guard Task.isCancelled == false else { return }
            self?.finishTest(result)
        }
        reload()
    }

    private func finishTest(_ result: Result<[String], any Error>) {
        testTask = nil
        switch result {
        case let .success(models):
            draft.availableModels = models
            if models.contains(draft.selectedModel) == false { draft.selectedModel = models.first ?? "" }
            testResult = models.isEmpty
                ? (AppStrings.localized("settings.llm.noModels"), false)
                : (String(format: AppStrings.localized("settings.llm.fetchSuccess"), models.count), true)
        case let .failure(error):
            testResult = (
                String(format: AppStrings.localized("settings.llm.fetchFailed"), error.localizedDescription),
                false
            )
        }
        reload()
    }
}
