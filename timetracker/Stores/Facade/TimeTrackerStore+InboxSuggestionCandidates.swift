import Foundation

extension TimeTrackerStore {
    /// The categories and tasks to suggest for an inbox item.
    func llmInboxSuggestionCandidates() -> LLMInboxSuggestionCandidates {
        LLMInboxSuggestionCandidates(
            tasks: tasks.filter { isTaskEligibleAsParent($0) && pastOccurrenceTaskIDs.contains($0.id) == false }
                .map { task in
                    LLMTaskCandidate(
                        id: task.id,
                        title: task.title,
                        path: path(for: task),
                        iconName: ChecklistVisualSanitizer.sanitizedIcon(task.iconName),
                        colorHex: ChecklistVisualSanitizer.sanitizedColor(task.colorHex)
                    )
                }
                .sorted { ($0.path, $0.id) < ($1.path, $1.id) },
            categories: taskCategories.map { category in
                LLMCategoryCandidate(
                    id: category.id,
                    title: category.title,
                    iconName: ChecklistVisualSanitizer.sanitizedIcon(category.iconName),
                    colorHex: ChecklistVisualSanitizer.sanitizedColor(category.colorHex)
                )
            }
        )
    }
}
