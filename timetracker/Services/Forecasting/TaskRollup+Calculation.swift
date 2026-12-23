import Foundation

extension TaskRollup {
    /// `children` are the rollups of the task's direct subtasks.
    init(
        task: TaskNode,
        ownWorkedSeconds: Int,
        checklistItems: [ChecklistItem],
        children: [TaskRollup],
        pace: (averageSeconds: Int, activeDayCount: Int)?,
        isForecastEligible: Bool
    ) {
        let progress = ChecklistProgress(
            taskID: task.id,
            totalCount: checklistItems.count,
            completedCount: checklistItems.count(where: \.isCompleted)
        )
        var forecast = isForecastEligible
            ? OwnForecast(task: task, workedSeconds: ownWorkedSeconds, progress: progress)
            : .disabled
        var sourceCount = forecast.remainingSeconds == nil ? 0 : 1
        var sourceLabel = sourceCount == 0 ? nil : AppStrings.localized("forecast.source.currentTask")
        var sourceTaskID = sourceCount == 0 ? nil : task.id
        let forecastChildren = isForecastEligible ? children.filter(\.isDisplayableForecast) : []
        if forecastChildren.isEmpty == false {
            sourceCount += forecastChildren.reduce(0) { $0 + $1.forecastSourceTaskCount }
            sourceTaskID = sourceCount == 1 ? forecastChildren.first?.forecastSourceTaskID : nil
            sourceLabel = String(format: AppStrings.localized("forecast.source.aggregate"), sourceCount)
            forecast = OwnForecast(
                remainingSeconds: forecastChildren.compactMap(\.remainingSeconds)
                    .reduce(forecast.remainingSeconds ?? 0, +),
                state: .aggregate,
                confidence: ([forecast.confidence] + forecastChildren.map(\.confidence)).contains(.high)
                    ? .high : .medium,
                reason: String(format: AppStrings.localized("forecast.reason.aggregate"), sourceCount)
            )
        }

        taskID = task.id
        workedSeconds = children.reduce(ownWorkedSeconds) { $0 + $1.workedSeconds }
        remainingSeconds = forecast.remainingSeconds
        projectedDays = if let remaining = forecast.remainingSeconds, remaining > 0 {
            pace.map { max(0.1, Double(remaining) / Double($0.averageSeconds)) }
        } else {
            0
        }
        historicalDailyAverageSeconds = pace?.averageSeconds
        historicalActiveDayCount = pace?.activeDayCount ?? 0
        checklistProgress = progress
        confidence = forecast.confidence
        reason = forecast.reason
        forecastState = forecast.state
        forecastSourceTaskCount = sourceCount
        forecastSourceTaskID = sourceTaskID
        forecastSourceLabel = sourceLabel
    }
}

/// What a task's own estimate, checklist and time say about the rest of it.
private struct OwnForecast {
    let remainingSeconds: Int?
    let state: ForecastState
    let confidence: ForecastConfidence
    let reason: String

    static let disabled = OwnForecast(
        remainingSeconds: nil,
        state: .disabled,
        confidence: .none,
        reason: AppStrings.localized("forecast.reason.categoryDisabled")
    )
}

private extension OwnForecast {
    init(task: TaskNode, workedSeconds: Int, progress: ChecklistProgress) {
        if progress.totalCount > 0, progress.completedCount == progress.totalCount {
            self.init(
                remainingSeconds: 0,
                state: .completed,
                confidence: .high,
                reason: AppStrings.localized("forecast.reason.completed")
            )
        } else if let estimate = TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds) {
            self.init(
                remainingSeconds: max(0, estimate - workedSeconds),
                state: .ready,
                confidence: .medium,
                reason: AppStrings.localized("forecast.reason.explicitEstimate")
            )
        } else if progress.totalCount == 0 {
            self.init(missing: .needsChecklist, reasonKey: "forecast.reason.needsChecklist")
        } else if progress.completedCount == 0 {
            self.init(missing: .needsCompletedItem, reasonKey: "forecast.reason.needsCompletedItem")
        } else if workedSeconds <= 0 {
            self.init(missing: .needsTrackedTime, reasonKey: "forecast.reason.needsTrackedTime")
        } else {
            let average = Double(workedSeconds) / Double(progress.completedCount)
            let openCount = progress.totalCount - progress.completedCount
            self.init(
                remainingSeconds: Int((average * Double(openCount)).rounded()),
                state: .ready,
                confidence: progress.completedCount >= 3 ? .high : .medium,
                reason: String(
                    format: AppStrings.localized("forecast.reason.checklistDetail"),
                    progress.completedCount,
                    progress.totalCount,
                    DurationFormatter.compact(Int(average.rounded()))
                )
            )
        }
    }

    init(missing state: ForecastState, reasonKey: String) {
        self.init(
            remainingSeconds: nil, state: state, confidence: .none, reason: AppStrings.localized(reasonKey)
        )
    }
}
