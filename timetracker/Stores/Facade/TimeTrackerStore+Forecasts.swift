import Foundation

struct ForecastDisplayItem: Equatable {
    let taskID: UUID
    let rollup: TaskRollup
}

extension TimeTrackerStore {
    func rollup(for taskID: UUID) -> TaskRollup? {
        rollupDomainStore.rollup(for: taskID)
    }

    /// Moves worked time and forecasts on to the present while a timer runs.
    func advanceRollups() {
        if activeSegments.isEmpty == false { refreshRollupDomain() }
    }

    /// The forecast of a task, or of the one subtask it comes from. A daily
    /// task leaves it to today's.
    func forecastDisplayItem(for taskID: UUID) -> ForecastDisplayItem? {
        guard let task = task(for: taskID), isForecastOnTodaysTask(task) == false,
              let rollup = rollup(for: taskID), rollup.isDisplayableForecast
        else { return nil }
        if rollup.checklistProgress.totalCount == 0,
           let sourceID = rollup.forecastSourceTaskID, let source = self.rollup(for: sourceID)
        {
            return ForecastDisplayItem(taskID: sourceID, rollup: source)
        }
        return ForecastDisplayItem(taskID: taskID, rollup: rollup)
    }

    /// The topmost forecast of every branch, the longest first.
    func forecastDisplayItems(limit: Int? = nil) -> [ForecastDisplayItem] {
        var items: [ForecastDisplayItem] = []
        var pending = rootTasks()
        while let task = pending.popLast() {
            if let item = forecastDisplayItem(for: task.id) {
                items.append(item)
            } else {
                pending += children(of: task)
            }
        }
        items.sort {
            let (left, right) = ($0.rollup.remainingSeconds ?? 0, $1.rollup.remainingSeconds ?? 0)
            guard left == right else { return left > right }
            return (task(for: $0.taskID)?.updatedAt ?? .distantPast) > (task(for: $1.taskID)?.updatedAt ?? .distantPast)
        }
        return limit.map { Array(items.prefix($0)) } ?? items
    }
}
