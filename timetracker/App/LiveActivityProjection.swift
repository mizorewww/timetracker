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
        let presentation = indexes.taskIdentityPresentation(for: taskID)
        let visual = presentation?.visual ?? TaskVisualPresentation(
            iconName: task?.iconName ?? "timer",
            colorHex: task?.colorHex ?? "0A84FF"
        )
        let paths = projectedPaths(for: presentation)

        return LiveActivityTaskProjection(
            title: SystemSurfaceLimits.title(presentation?.title ?? task?.title ?? fallbackTitle),
            path: SystemSurfaceLimits.path(paths.readable),
            abbreviatedPath: SystemSurfaceLimits.path(paths.abbreviated),
            iconName: visual.symbolName,
            colorHex: visual.colorHex
        )
    }

    private func projectedPaths(
        for presentation: TaskIdentityPresentation?
    ) -> (readable: String, abbreviated: String) {
        guard let breadcrumb = presentation?.breadcrumb else {
            let defaultPath = AppStrings.localized("live.timer.defaultPath")
            return (defaultPath, defaultPath)
        }
        return breadcrumb.isRoot
            ? (AppStrings.rootTask, AppStrings.rootTask)
            : (breadcrumb.readable, breadcrumb.abbreviated)
    }
}
