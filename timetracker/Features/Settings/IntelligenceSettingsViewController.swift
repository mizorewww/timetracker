import UIKit

/// The AI connection, its prompts and automatic suggestions.
final class IntelligenceSettingsViewController: SettingsPageViewController {
    override func makeSections() -> [ListSection] {
        let context = context
        let preferences = store.preferences
        let isConfigured = preferences.isLLMConfigured
        return [
            ListSection(id: "connection", rows: [
                ListRow.text(
                    id: "configure",
                    title: AppStrings.localized("settings.llm.configure"),
                    value: isConfigured
                        ? preferences.llmSelectedModel
                        : AppStrings.localized("settings.llm.needsSetup"),
                    showsDisclosure: true,
                    identifier: "settings.llm.configure"
                ) {
                    context.presentationRouter.presentLLMConfiguration(using: context.store)
                }
                .icon("slider.horizontal.3", .systemPurple),
            ]),
            ListSection(id: "automatic", footer: AppStrings.localized("settings.llm.footer"), rows: [
                ListRow.toggle(
                    id: "automaticSuggestions",
                    title: AppStrings.localized("settings.llm.automaticSuggestions"),
                    isOn: preferences.llmAutomaticSuggestionsEnabled,
                    isEnabled: isConfigured
                ) { value in
                    context.store.setLLMAutomaticSuggestionsEnabled(value)
                }
                .icon("sparkles", .systemPurple),
            ]),
            ListSection(id: "prompts", rows: LLMPromptKind.allCases.map { kind in
                ListRow.text(
                    id: kind.rawValue,
                    title: AppStrings.localized(kind.settingsEditTitleKey),
                    showsDisclosure: true,
                    identifier: "\(kind.settingsAccessibilityID).edit"
                ) {
                    context.presentationRouter.presentLLMPrompt(kind, using: context.store)
                }
                .icon(kind.settingsSystemImage, kind.settingsTint)
            }),
        ]
    }
}
