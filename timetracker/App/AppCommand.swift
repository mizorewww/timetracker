import UIKit

/// The menu bar's commands, which are also the hardware-keyboard shortcuts.
/// They act on the scene whose responder chain receives them.
enum AppCommand: String, CaseIterable {
    case newTask
    case captureInbox
    case addTime
    case settings
    case chooseTaskToStart
    case startSelectedTask
    case stopSelectedTask
    case startPomodoro
    case addSubtask
    case newTaskCategory
    case archiveSelectedTask
    case showToday
    case showInbox
    case showTasks
    case showPomodoro
    case showAnalytics
    case refreshData

    init?(_ command: UICommand) {
        guard let rawValue = command.propertyList as? String else { return nil }
        self.init(rawValue: rawValue)
    }

    var title: String {
        switch self {
        case .newTask: AppStrings.newTask
        case .captureInbox: AppStrings.localized("inbox.quickCapture.title")
        case .addTime: AppStrings.addTime
        case .settings: AppStrings.localized("menu.settings")
        case .chooseTaskToStart: AppStrings.localized("menu.chooseTaskToStart")
        case .startSelectedTask: AppStrings.localized("menu.startSelectedTask")
        case .stopSelectedTask: AppStrings.localized("menu.stopSelectedTask")
        case .startPomodoro: AppStrings.localized("menu.startPomodoro")
        case .addSubtask: AppStrings.localized("menu.addSubtask")
        case .newTaskCategory: AppStrings.localized("taskCategory.new")
        case .archiveSelectedTask: AppStrings.localized("menu.archiveSelectedTask")
        case .showToday, .showInbox, .showTasks, .showPomodoro, .showAnalytics: destination?.title ?? ""
        case .refreshData: AppStrings.localized("menu.refreshData")
        }
    }

    /// The title while the menu is open.
    func title(in context: SceneContext) -> String {
        let store = context.store
        return switch self {
        case .chooseTaskToStart where store.timerPickerMode == .switchTimer:
            AppStrings.localized("menu.chooseTaskToSwitchTo")
        case .startSelectedTask where store.openWorkTask.map(store.timerActionKind) == .switchTimer:
            AppStrings.localized("menu.switchToSelectedTask")
        default:
            title
        }
    }

    private var shortcut: (input: String, modifiers: UIKeyModifierFlags)? {
        switch self {
        case .newTask: ("n", .command)
        case .captureInbox: ("i", [.command, .shift])
        case .addTime: ("m", [.command, .shift])
        case .settings: (",", .command)
        case .startSelectedTask: ("s", [.command, .shift])
        case .startPomodoro: ("p", [.command, .shift])
        case .showToday: ("1", .command)
        case .showInbox: ("2", .command)
        case .showTasks: ("3", .command)
        case .showPomodoro: ("4", .command)
        case .showAnalytics: ("5", .command)
        case .refreshData: ("r", .command)
        case .chooseTaskToStart, .stopSelectedTask, .addSubtask, .newTaskCategory,
             .archiveSelectedTask: nil
        }
    }

    private var destination: TimeTrackerStore.DesktopDestination? {
        switch self {
        case .showToday: .today
        case .showInbox: .inbox
        case .showTasks: .tasks
        case .showPomodoro: .pomodoro
        case .showAnalytics: .analytics
        default: nil
        }
    }
}

// MARK: - Running

extension AppCommand {
    func isEnabled(in context: SceneContext) -> Bool {
        let store = context.store
        let canPresent = context.presentationRouter.canPresent
        let task = store.openTask
        return switch self {
        case .newTask, .captureInbox, .addTime, .settings, .newTaskCategory:
            canPresent
        case .chooseTaskToStart:
            canPresent && store.tasks.contains(where: store.isTaskAvailableForTracking)
        case .startSelectedTask:
            store.openWorkTask.map { store.isTaskAvailableForTracking($0) && store.activeSegment(for: $0.id) == nil } ?? false
        case .stopSelectedTask:
            store.openWorkTask.flatMap { store.activeSegment(for: $0.id) } != nil
        case .startPomodoro:
            // Starting over would cancel the running one.
            store.activePomodoroRun == nil && focusTask(in: store) != nil
        case .addSubtask:
            canPresent && task.map(store.isTaskVisible) ?? false
        case .archiveSelectedTask:
            task.map { store.isTaskVisible($0) && !store.hasActiveTimer(inTaskSubtree: $0.id) } ?? false
        case .showToday, .showInbox, .showTasks, .showPomodoro, .showAnalytics:
            // A sheet belongs to the page it covers.
            canPresent
        case .refreshData:
            true
        }
    }

    /// What Start Pomodoro starts with: the task on screen.
    private func focusTask(in store: TimeTrackerStore) -> TaskNode? {
        let task = store.desktopDestination == .pomodoro ? store.focusTask : store.openWorkTask
        return task.flatMap { store.isTaskAvailableForTracking($0) ? $0 : nil }
    }

    /// Runs the command; a failure is reported in the same scene.
    func perform(in context: SceneContext) {
        let store = context.store
        let router = context.presentationRouter
        switch self {
        case .newTask:
            router.presentNewTask(using: store)
        case .captureInbox:
            router.present(.inboxCapture())
        case .addTime:
            router.presentManualTime(using: store)
        case .settings:
            router.present(.settings(nil))
        case .chooseTaskToStart:
            router.present(.startTaskPicker)
        case .startSelectedTask:
            guard let task = store.openWorkTask else { return }
            context.start(task, onItsDay: true)
        case .stopSelectedTask:
            guard let segment = store.openWorkTask.flatMap({ store.activeSegment(for: $0.id) }) else { return }
            context.stop(segment)
        case .startPomodoro:
            guard let task = focusTask(in: store) else { return }
            context.startFocus(task)
        case .addSubtask:
            guard let task = store.openTask else { return }
            router.presentNewTask(
                using: store,
                parentID: task.id,
                preservingDestination: store.desktopDestination
            )
        case .newTaskCategory:
            router.present(.taskCategoryEditor(TaskCategoryEditorDraft()))
        case .archiveSelectedTask:
            guard let task = store.openTask else { return }
            router.archiveTasks([task.id], using: store)
        case .showToday, .showInbox, .showTasks, .showPomodoro, .showAnalytics:
            guard let destination else { return }
            store.chooseDestination(destination)
        case .refreshData:
            store.refreshQuietly()
        }
    }
}

// MARK: - Menu bar

extension AppCommand {
    static func buildMenu(with builder: UIMenuBuilder) {
        // One window and no documents: New makes a task, and the shortcuts of
        // Duplicate and Page Setup are free for the app's own commands.
        for menu in [UIMenu.Identifier.newItem, .document, .print] {
            builder.remove(menu: menu)
        }
        // Text here has no fonts. A line is a text, a heading or a task, with the keys of Notes.
        for menu in [UIMenu.Identifier.font, .text] { builder.remove(menu: menu) }
        builder.insertChild(UIMenu(options: .displayInline, children: [
            ("page.toolbar.text", #selector(PageEditorViewController.formatAsText), "b"),
            ("page.toolbar.heading", #selector(PageEditorViewController.formatAsHeading), "h"),
            ("page.toolbar.task", #selector(PageEditorViewController.formatAsTask), "l"),
        ].map { UIKeyCommand(title: AppStrings.localized($0), action: $1, input: $2, modifierFlags: [.command, .shift]) }), atStartOfMenu: .format)
        // There is no help book, only the menu's search field.
        builder.replaceChildren(ofMenu: .help) { _ in [] }
        builder.insertChild(group([.newTask, .captureInbox, .addTime]), atStartOfMenu: .file)

        let settings = group([.settings], identifier: .preferences)
        if builder.menu(for: .preferences) == nil {
            builder.insertSibling(settings, afterMenu: .about)
        } else {
            builder.replace(menu: .preferences, with: settings)
        }

        builder.insertSibling(UIMenu(title: AppStrings.localized("menu.task"), children: [
            group([.chooseTaskToStart, .startSelectedTask, .stopSelectedTask, .startPomodoro]),
            group([.addSubtask, .newTaskCategory]),
            group([.archiveSelectedTask]),
        ]), beforeMenu: .view)

        builder.insertChild(group([.refreshData]), atEndOfMenu: .view)
        builder.insertChild(
            group([.showToday, .showInbox, .showTasks, .showPomodoro, .showAnalytics]),
            atStartOfMenu: .view
        )
    }

    private static func group(_ commands: [AppCommand], identifier: UIMenu.Identifier? = nil) -> UIMenu {
        UIMenu(identifier: identifier, options: .displayInline, children: commands.map(\.menuElement))
    }

    private var menuElement: UICommand {
        let action = #selector(RootViewController.performAppCommand)
        guard let shortcut else {
            return UICommand(title: title, action: action, propertyList: rawValue)
        }
        return UIKeyCommand(
            title: title,
            action: action,
            input: shortcut.input,
            modifierFlags: shortcut.modifiers,
            propertyList: rawValue
        )
    }
}
