import Foundation

struct TaskRollupHistoricalPace: Equatable {
    let averageSeconds: Int
    let activeDayCount: Int
}

struct TaskRollupCalculationContext {
    let service = TaskRollupService()
    let taskByID: [UUID: TaskNode]
    let childrenByParent: [UUID?: [TaskNode]]
    let ownWorkedSecondsByTaskID: [UUID: Int]
    let checklistItemsByTaskID: [UUID: [ChecklistItem]]
    let historicalPaceByTaskID: [UUID: TaskRollupHistoricalPace]
    let forecastEligibleTaskIDs: Set<UUID>?
    private var rollups: [UUID: TaskRollup] = [:]

    init(
        taskByID: [UUID: TaskNode],
        childrenByParent: [UUID?: [TaskNode]],
        ownWorkedSecondsByTaskID: [UUID: Int],
        checklistItemsByTaskID: [UUID: [ChecklistItem]],
        historicalPaceByTaskID: [UUID: TaskRollupHistoricalPace],
        forecastEligibleTaskIDs: Set<UUID>?
    ) {
        self.taskByID = taskByID
        self.childrenByParent = childrenByParent
        self.ownWorkedSecondsByTaskID = ownWorkedSecondsByTaskID
        self.checklistItemsByTaskID = checklistItemsByTaskID
        self.historicalPaceByTaskID = historicalPaceByTaskID
        self.forecastEligibleTaskIDs = forecastEligibleTaskIDs
    }

    /// `order` names subtasks before their parents.
    mutating func rollups(inOrder order: [UUID]) -> [UUID: TaskRollup] {
        for taskID in order {
            build(taskID: taskID)
        }
        return rollups
    }

    private mutating func build(taskID: UUID) {
        guard let task = taskByID[taskID] else { return }
        let childRollups = (childrenByParent[taskID] ?? []).compactMap { rollups[$0.id] }
        let ownWorked = ownWorkedSecondsByTaskID[taskID] ?? 0
        let items = checklistItemsByTaskID[taskID] ?? []
        let progress = ChecklistProgress(
            taskID: taskID, totalCount: items.count, completedCount: items.count(where: \.isCompleted)
        )
        let ownForecast = service.ownChecklistForecast(task: task, ownWorkedSeconds: ownWorked, progress: progress)
        let worked = ownWorked + childRollups.reduce(0) { $0 + $1.workedSeconds }
        let resolver = TaskRollupResolutionService(
            service: service,
            forecastEligibleTaskIDs: forecastEligibleTaskIDs
        )
        let forecast = resolver.resolve(
            task: task,
            progress: progress,
            ownForecast: ownForecast,
            childRollups: childRollups
        )
        let estimate = forecast.remainingSeconds.map { max(worked + $0, worked) }
        let pace = historicalPaceByTaskID[taskID]
        let sourceIDs = Array(
            service.orderedUnique(forecast.sourceIDs)
                .prefix(TaskRollupResolutionService.maximumSampledSourceIDs)
        )

        rollups[taskID] = TaskRollup(
            taskID: taskID,
            workedSeconds: worked,
            estimatedTotalSeconds: estimate,
            remainingSeconds: forecast.remainingSeconds,
            projectedDays: service.projectedDays(for: forecast.remainingSeconds, dailyAverageSeconds: pace?.averageSeconds),
            historicalDailyAverageSeconds: pace?.averageSeconds,
            historicalActiveDayCount: pace?.activeDayCount ?? 0,
            checklistProgress: progress,
            confidence: estimate == nil ? .none : resolver.confidence(
                ownForecast: ownForecast,
                childRollups: childRollups,
                estimate: estimate
            ),
            reason: forecast.reason,
            forecastState: forecast.state,
            forecastSourceTaskCount: forecast.sourceCount,
            forecastSourceTaskIDs: sourceIDs,
            forecastSourceLabel: service.sourceLabel(
                sourceCount: forecast.sourceCount,
                sampledSourceIDs: sourceIDs,
                ownTaskID: taskID,
                hasOwnSource: ownForecast.contributesSource
            )
        )
    }
}
