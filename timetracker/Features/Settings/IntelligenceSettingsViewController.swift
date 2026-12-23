import UIKit

/// The AI connection, its prompts and automatic suggestions.
final class IntelligenceSettingsViewController: SettingsPageViewController {
    override func makeSections() -> [ListSection] {
        let context = context
        let preferences = store.preferences
        let isConfigured = preferences.isLLMConfigured
        var rows = [
            ListRow.text(
                id: "configure",
                title: AppStrings.localized("settings.llm.configure"),
                showsDisclosure: true,
                identifier: "settings.llm.configure"
            ) {
                context.presentationRouter.presentLLMConfiguration(using: context.store)
            }
            .icon("slider.horizontal.3", .systemPurple),
        ]
        rows += LLMPromptKind.allCases.map { kind in
            ListRow.text(
                id: kind.rawValue,
                title: AppStrings.localized(kind.settingsEditTitleKey),
                showsDisclosure: true,
                identifier: "\(kind.settingsAccessibilityID).edit"
            ) {
                context.presentationRouter.presentLLMPrompt(kind, using: context.store)
            }
            .icon(kind.settingsSystemImage, kind.settingsTint)
        }
        rows.append(ListRow.text(
            id: "connection",
            title: AppStrings.localized("settings.llm.connection"),
            value: AppStrings.localized(isConfigured ? "settings.llm.ready" : "settings.llm.needsSetup")
        )
        .icon(
            isConfigured ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
            isConfigured ? .systemGreen : .systemOrange
        ))
        if isConfigured {
            rows.append(ListRow.text(
                id: "model",
                title: AppStrings.localized("settings.llm.model"),
                value: preferences.llmSelectedModel
            )
            .icon("cpu", .systemIndigo))
            rows.append(ListRow.text(
                id: "reasoningEffort",
                title: AppStrings.localized("settings.llm.reasoningEffort"),
                value: AppStrings.localized(preferences.llmReasoningEffort.localizationKey)
            )
            .icon("brain.head.profile", .systemPurple))
        }
        rows.append(ListRow.toggle(
            id: "automaticSuggestions",
            title: AppStrings.localized("settings.llm.automaticSuggestions"),
            isOn: preferences.llmAutomaticSuggestionsEnabled,
            isEnabled: isConfigured
        ) { value in
            context.store.setLLMAutomaticSuggestionsEnabled(value)
        }
        .icon("sparkles", .systemPurple))
        return [ListSection(
            id: "llm",
            header: AppStrings.localized("settings.llm"),
            footer: AppStrings.localized("settings.llm.footer"),
            rows: rows
        )]
    }
}
