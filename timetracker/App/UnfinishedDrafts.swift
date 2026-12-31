import Foundation

/// What was typed on this device and not added yet. It outlives the app being
/// ended, and goes when it is added or thrown away.
enum UnfinishedDrafts {
    static var inbox: String {
        get { AppDefaults.shared.string(forKey: "unfinished.inbox") ?? "" }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.inbox") }
    }

    static var inboxCapture: String {
        get { AppDefaults.shared.string(forKey: "unfinished.inboxCapture") ?? "" }
        set { AppDefaults.shared.set(newValue, forKey: "unfinished.inboxCapture") }
    }

    private static let newTaskKey = "unfinished.newTask"
    private static var newTaskAtLaunch = AppDefaults.shared.data(forKey: newTaskKey)

    static func keepNewTask(_ draft: TaskEditorDraft?) {
        AppDefaults.shared.set(draft.flatMap { try? JSONEncoder().encode($0) }, forKey: newTaskKey)
    }

    /// The new task that was open when the app ended, for one window.
    static func takeNewTaskAtLaunch() -> TaskEditorDraft? {
        defer { newTaskAtLaunch = nil }
        return newTaskAtLaunch.flatMap { try? JSONDecoder().decode(TaskEditorDraft.self, from: $0) }
    }
}
