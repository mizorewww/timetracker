import Foundation

/// How text the user (or a model) entered is cleaned up before it is stored.
nonisolated enum UserText {
    /// A name on one line. Throws when nothing is left of it.
    static func name(_ text: String, of subject: MissingNameError) throws -> String {
        let name = singleLine(text)
        guard name.isEmpty == false else { throw subject }
        return name
    }

    /// Nil when there is nothing but whitespace.
    static func note(_ text: String?) -> String? {
        let note = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return note?.isEmpty == false ? note : nil
    }

    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.isEmpty == false }
            .joined(separator: " ")
    }
}

/// What cannot be saved without a name.
nonisolated enum MissingNameError: LocalizedError, Equatable {
    case task
    case category
    case inboxItem
    case countdownEvent
    case checklistItem

    var errorDescription: String? {
        switch self {
        case .task: Self.required("persistence.field.taskName")
        case .category: Self.required("persistence.field.categoryName")
        case .inboxItem: Self.required("inbox.persistence.field.title")
        case .countdownEvent: AppStrings.localized("settings.countdown.title.error.empty")
        case .checklistItem: AppStrings.localized("checklist.draft.error.titleRequired")
        }
    }

    private static func required(_ key: String) -> String {
        String.localizedStringWithFormat(
            AppStrings.localized("persistence.error.requiredFormat"), AppStrings.localized(key)
        )
    }
}
