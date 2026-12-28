import SwiftUI

struct WatchAllTasksView: View {
    @Environment(\.dismiss) private var dismiss

    let store: WatchAppStore
    @State private var longPressedTask: WatchRecentTaskSnapshot?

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
                        isDialogPresented: longPressedTask != nil,
                        onTap: {
                            if activeTaskIDs.contains(task.taskID) == false {
                                store.startTask(task.taskID, alongside: false)
                            }
                            dismiss()
                        },
                        onLongPress: {
                            longPressedTask = task
                        }
                    )
                }
            }
        }
        .navigationTitle("watch.tasks.all")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            longPressedTask?.title ?? "",
            isPresented: Binding(
                get: { longPressedTask != nil },
                set: { if !$0 { longPressedTask = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let task = longPressedTask {
                Button("watch.action.switch") {
                    store.startTask(task.taskID, alongside: false)
                    dismiss()
                }
                Button("watch.action.runAlongside") {
                    store.startTask(task.taskID, alongside: true)
                    dismiss()
                }
            }
        }
    }
}
