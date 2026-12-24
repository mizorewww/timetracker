import Foundation

nonisolated struct LiveActivityTaskProjection: Equatable {
    let title: String
    let path: String
    let abbreviatedPath: String
    let iconName: String
    let colorHex: String
}

nonisolated struct LiveActivityProjectionService {
    func primarySegment(
        from activeSegments: [TimeSegment],
        now: Date
    ) -> TimeSegment? {
        activeSegments
            .filter { $0.deletedAt == nil && $0.startedAt <= now }
            .min {
                if $0.startedAt != $1.startedAt {
                    return $0.startedAt < $1.startedAt
                }
                return $0.id < $1.id
            }
    }

    func taskProjection(
        taskID: UUID,
        indexes: TaskTreeIndexes,
        fallbackTitle: String
    ) -> LiveActivityTaskProjection {
        let task = indexes.taskByID[taskID]
        let visual = TaskVisualPresentation(iconName: task?.iconName, colorHex: task?.colorHex)
        let paths = paths(of: task, in: indexes)
        return LiveActivityTaskProjection(
            title: SystemSurfaceLimits.title(task?.title ?? fallbackTitle),
            path: SystemSurfaceLimits.path(paths.full),
            abbreviatedPath: SystemSurfaceLimits.path(paths.initials),
            iconName: visual.symbolName,
            colorHex: visual.colorHex
        )
    }

    /// A long way to a task loses its middle.
    private func paths(of task: TaskNode?, in indexes: TaskTreeIndexes) -> (full: String, initials: String) {
        guard let task else {
            let text = AppStrings.localized("live.timer.defaultPath")
            return (text, text)
        }
        let parents = TaskTreeService.ancestorIDs(of: task.id, taskByID: indexes.taskByID)
            .reversed().compactMap { indexes.taskByID[$0]?.title }
        guard parents.isEmpty == false else { return (AppStrings.rootTask, AppStrings.rootTask) }
        var titles = parents + [task.title]
        if titles.count > 4 { titles.replaceSubrange(1 ..< titles.count - 2, with: ["…"]) }
        return (
            "/" + titles.joined(separator: "/"),
            "/" + titles.map { String($0.prefix(1)) }.joined(separator: "/")
        )
    }
}
