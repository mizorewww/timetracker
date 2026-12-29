import SwiftUI

struct WatchAllTasksView: View {
    @Environment(\.dismiss) private var dismiss

    let store: WatchAppStore

    private var snapshot: WatchStateSnapshot {
        store.snapshot
    }

    private var activeTaskIDs: Set<UUID> {
        Set(snapshot.activeTimers.map(\.taskID))
    }

    private var hasActiveTimers: Bool {
        snapshot.activeTimers.isEmpty == false
    }

    private var sortedTasks: [WatchRecentTaskSnapshot] {
        snapshot.recentTasks.sorted { lhs, rhs in
            let lhsPath = lhs.path.isEmpty ? lhs.title : "\(lhs.path) / \(lhs.title)"
            let rhsPath = rhs.path.isEmpty ? rhs.title : "\(rhs.path) / \(rhs.title)"
            return lhsPath.localizedStandardCompare(rhsPath) == .orderedAscending
        }
    }

    var body: some View {
        List {
            if sortedTasks.isEmpty {
                Text("watch.tasks.empty.title")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(sortedTasks) { task in
                    WatchTaskActionRow(
                        task: task,
                        isRunning: activeTaskIDs.contains(task.taskID),
                        hasActiveTimers: hasActiveTimers,
                        showPath: true,
                        onSwitch: {
                            if activeTaskIDs.contains(task.taskID) == false {
                                store.startTask(task.taskID, alongside: false)
                            }
                            dismiss()
                        },
                        onRunAlongside: {
                            store.startTask(task.taskID, alongside: true)
                            dismiss()
                        }
                    )
                }
            }
        }
        .navigationTitle("watch.tasks.all")
        .navigationBarTitleDisplayMode(.inline)
    }
}
