import UIKit

/// What one operation of a plan does, in the words of the review.
struct AITaskPlanChange: Hashable {
    enum Kind: String {
        case reuse, create, update, archive, delete
    }

    enum Value: Hashable {
        case text(String)
        case symbol(String)
        case color(hex: String)
    }

    struct Field: Hashable {
        let title: String
        let before: Value
        let after: Value
    }

    let kind: Kind
    let isDestructive: Bool
    let title: String
    let context: String
    let fields: [Field]
}

// MARK: - From a plan

extension LLMTaskWorkspacePlan {
    var mutationCount: Int {
        operations.count { $0.kind != .reuse }
    }

    var hasDestructiveOperations: Bool {
        operations.contains(where: \.isDestructive)
    }

    var localizedSummary: String {
        func count(_ kind: AITaskPlanChange.Kind) -> Int64 {
            Int64(operations.count { $0.kind == kind })
        }
        return String.localizedStringWithFormat(
            AppStrings.localized("aiTaskPlan.changes.summaryFormat"),
            count(.create), count(.update), count(.archive), count(.delete), count(.reuse)
        )
    }

    var changes: [AITaskPlanChange] {
        let names = WorkspaceNames(self)
        return operations.map { operation in
            AITaskPlanChange(
                kind: operation.kind,
                isDestructive: operation.isDestructive,
                title: operation.title(names),
                context: operation.context(names),
                fields: operation.fields(names)
            )
        }
    }
}

/// Titles and paths once the whole plan is applied. An operation only knows
/// the path its task had before.
private struct WorkspaceNames {
    private let categories: [UUID: String]
    private let paths: [UUID: String]

    init(_ plan: LLMTaskWorkspacePlan) {
        categories = Dictionary(
            (plan.originalSnapshot.categories + plan.resultingSnapshot.categories).map { ($0.id, $0.title) },
            uniquingKeysWith: { $1 }
        )
        paths = Dictionary(plan.resultingSnapshot.tasks.map { ($0.id, $0.path) }, uniquingKeysWith: { $1 })
    }

    func category(_ id: UUID) -> String {
        categories[id] ?? AppStrings.localized("aiTaskPlan.diff.value.unavailable")
    }

    func path(_ taskID: UUID) -> String {
        paths[taskID] ?? AppStrings.localized("aiTaskPlan.diff.value.unavailable")
    }
}

private extension AITaskWorkspaceOperation {
    var kind: AITaskPlanChange.Kind {
        switch self {
        case .useExistingCategory: .reuse
        case .createCategory, .createTask, .createChecklistItem: .create
        case .updateCategory, .updateTask, .restoreTask, .updateChecklistItem: .update
        case .archiveTask: .archive
        case .deleteCategory, .deleteChecklistItem: .delete
        }
    }

    /// Dropping a quantity goal also deletes the progress recorded for it.
    var isDestructive: Bool {
        if case let .updateTask(before, after) = self {
            return before.quantityGoal != nil && after.quantityGoal == nil
        }
        return kind == .archive || kind == .delete
    }

    func title(_ names: WorkspaceNames) -> String {
        switch self {
        case let .useExistingCategory(id): names.category(id)
        case let .createCategory(category), let .updateCategory(_, category), let .deleteCategory(category, _):
            category.title
        case let .createTask(task), let .updateTask(_, task), let .archiveTask(task, _, _), let .restoreTask(_, task):
            names.path(task.id)
        case let .createChecklistItem(item), let .updateChecklistItem(_, item), let .deleteChecklistItem(item):
            item.title
        }
    }

    func context(_ names: WorkspaceNames) -> String {
        func format(_ key: String, _ argument: any CVarArg) -> String {
            String.localizedStringWithFormat(AppStrings.localized(key), argument)
        }
        switch self {
        case .useExistingCategory, .updateCategory:
            return AppStrings.localized("aiTaskPlan.diff.field.category")
        case .createCategory:
            return AppStrings.localized("aiTaskPlan.operation.categoryCreated")
        case let .deleteCategory(_, rootTaskIDs):
            return format("aiTaskPlan.operation.categoryDeleteImpactFormat", Int64(rootTaskIDs.count))
        case let .createTask(task), let .updateTask(_, task), let .restoreTask(_, task):
            // Subtasks follow their root task's category.
            guard task.parentID == nil else { return "" }
            guard let categoryID = task.categoryID else { return AppStrings.localized("taskCategory.uncategorized") }
            return format("aiTaskPlan.operation.taskCategoryFormat", names.category(categoryID))
        case let .archiveTask(_, _, descendantIDs):
            return format("aiTaskPlan.operation.archiveImpactFormat", Int64(descendantIDs.count))
        case let .createChecklistItem(item), let .updateChecklistItem(_, item), let .deleteChecklistItem(item):
            return format("aiTaskPlan.operation.checklistTaskFormat", names.path(item.taskID))
        }
    }

    func fields(_ names: WorkspaceNames) -> [AITaskPlanChange.Field] {
        switch self {
        case let .updateCategory(before, after):
            let edit = Edit(before: before, after: after)
            return [
                edit.field("title", \.title) { .text($0) },
                edit.field("icon", \.iconName) { .symbol($0) },
                edit.field("color", \.colorHex) { .color(hex: $0) },
                edit.field("forecast", \.includesInForecast, as: AITaskPlanChange.Value.boolean),
            ].compactMap(\.self)
        case let .createTask(task):
            // Worked out by the model, and a recurrence cannot be moved later.
            var undated = task
            undated.dueAt = nil
            undated.dailyRecurrence = nil
            let edit = Edit(before: undated, after: task)
            return [edit.dueDate, edit.recurrence].compactMap(\.self)
        case let .updateTask(before, after):
            let edit = Edit(before: before, after: after)
            let path = before.parentID == after.parentID ? nil : AITaskPlanChange.Field(
                title: AppStrings.localized("aiTaskPlan.diff.field.path"),
                before: .text(before.path),
                after: .text(names.path(after.id))
            )
            return [
                edit.field("title", \.title) { .text($0) },
                path,
                edit.field("category", \.categoryID) { .optional($0.map(names.category)) },
                edit.field("notes", \.notes) { .optional($0.isEmpty ? nil : $0) },
                edit.field("estimatedTime", \.estimatedMinutes) { minutes in
                    .optional(minutes.map {
                        String.localizedStringWithFormat(AppStrings.localized("common.minutes"), $0)
                    })
                },
                edit.dueDate,
                edit.field("icon", \.iconName) { .symbol($0) },
                edit.field("color", \.colorHex) { .color(hex: $0) },
                edit.field("quantityGoal", \.quantityGoal) { .optional($0?.localizedSummary) },
                edit.recurrence,
            ].compactMap(\.self)
        case let .updateChecklistItem(before, after):
            let edit = Edit(before: before, after: after)
            return [
                edit.field("title", \.title) { .text($0) },
                edit.field("completion", \.isCompleted, as: AITaskPlanChange.Value.boolean),
                edit.field("icon", \.iconName) { .symbol($0) },
                edit.field("color", \.colorHex) { .color(hex: $0) },
            ].compactMap(\.self)
        default:
            return []
        }
    }
}

private struct Edit<Entity> {
    let before: Entity
    let after: Entity

    /// Nil where the edit leaves the value alone.
    func field<Property: Equatable>(
        _ name: String,
        _ property: KeyPath<Entity, Property>,
        as value: (Property) -> AITaskPlanChange.Value
    ) -> AITaskPlanChange.Field? {
        guard before[keyPath: property] != after[keyPath: property] else { return nil }
        return AITaskPlanChange.Field(
            title: AppStrings.localized("aiTaskPlan.diff.field.\(name)"),
            before: value(before[keyPath: property]),
            after: value(after[keyPath: property])
        )
    }
}

private extension Edit<AITaskWorkspaceTask> {
    var dueDate: AITaskPlanChange.Field? {
        field("dueDate", \.dueAt) {
            .optional($0?.formatted(.dateTime.year().month(.abbreviated).day().hour().minute()))
        }
    }

    var recurrence: AITaskPlanChange.Field? {
        field("recurrence", \.dailyRecurrence) { .optional($0?.localizedSummary) }
    }
}

private extension AITaskPlanChange.Value {
    static func optional(_ text: String?) -> Self {
        .text(text ?? AppStrings.localized("common.none"))
    }

    static func boolean(_ value: Bool) -> Self {
        .text(AppStrings.localized(value ? "aiTaskPlan.diff.value.yes" : "aiTaskPlan.diff.value.no"))
    }

    var spoken: String {
        switch self {
        case let .text(text), let .symbol(text): text
        case let .color(hex): TaskColorPalette.accessibilityName(for: hex)
        }
    }
}

private extension TaskQuantityGoalDraft {
    var localizedSummary: String {
        String.localizedStringWithFormat(
            AppStrings.localized("aiTaskPlan.diff.value.quantityGoalFormat"), Int64(targetAmount), unitLabel
        )
    }
}

private extension TaskDailyRecurrenceDraft {
    var localizedSummary: String {
        String.localizedStringWithFormat(
            AppStrings.localized("aiTaskPlan.diff.value.recurrenceFormat"),
            AppStrings.localized("task.recurrence.editor.everyDay"),
            AppStrings.localized(isEnabled ? "aiTaskPlan.diff.value.active" : "aiTaskPlan.diff.value.paused"),
            startDayKey,
            timeZoneIdentifier
        )
    }
}

// MARK: - As a row

extension AITaskPlanChange {
    var row: DetailRow {
        let heading = NSMutableAttributedString()
        heading.add(localizedKind, tint, weight: .semibold)
        heading.add("  \(context)", .secondaryLabel)
        return DetailRow(
            icon: .init(symbol: symbol, tint: tint),
            title: title,
            lines: [.attributed(heading)] + fields.map { .attributed($0.line) },
            spoken: .init(
                label: ([localizedKind, title, context].filter { $0.isEmpty == false } + fields.map(\.spoken))
                    .joined(separator: ", "),
                value: ""
            )
        )
    }

    private var localizedKind: String {
        AppStrings.localized("aiTaskPlan.operation.\(kind.rawValue)")
    }

    private var symbol: String {
        switch kind {
        case .reuse: "arrow.triangle.merge"
        case .create: "plus.circle.fill"
        case .update: "pencil.circle.fill"
        case .archive: "archivebox.fill"
        case .delete: "trash.circle.fill"
        }
    }

    private var tint: UIColor {
        if isDestructive { return .systemRed }
        return switch kind {
        case .reuse: .systemTeal
        case .create: .systemGreen
        case .update, .archive, .delete: .systemBlue
        }
    }
}

private extension AITaskPlanChange.Field {
    var line: NSAttributedString {
        let line = NSMutableAttributedString()
        line.add("\(title)  ", .secondaryLabel, weight: .semibold)
        line.add(before, .secondaryLabel)
        line.add(" ", .secondaryLabel)
        line.add(symbol: "arrow.forward", .tertiaryLabel)
        line.add(" ", .secondaryLabel)
        line.add(after, .label)
        return line
    }

    var spoken: String {
        [
            title,
            "\(AppStrings.localized("aiTaskPlan.diff.before")): \(before.spoken)",
            "\(AppStrings.localized("aiTaskPlan.diff.after")): \(after.spoken)",
        ].joined(separator: ", ")
    }
}

private extension NSMutableAttributedString {
    func add(_ text: String, _ color: UIColor, weight: UIFont.Weight = .regular) {
        append(NSAttributedString(string: text, attributes: [
            .font: Theme.font(.subheadline, weight: weight), .foregroundColor: color,
        ]))
    }

    func add(symbol: String, _ color: UIColor) {
        guard let image = UIImage(systemName: symbol) else { return }
        let glyph = NSMutableAttributedString(attachment: NSTextAttachment(image: image))
        glyph.addAttributes(
            [.font: Theme.font(.subheadline), .foregroundColor: color],
            range: NSRange(location: 0, length: glyph.length)
        )
        append(glyph)
    }

    func add(_ value: AITaskPlanChange.Value, _ color: UIColor) {
        switch value {
        case let .text(text):
            add(text, color)
        case let .symbol(name):
            add(symbol: name, color)
        case let .color(hex):
            add(symbol: "circle.fill", UIColor(swatchHex: hex))
            add(" \(value.spoken)", color)
        }
    }
}
