import CoreData
import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class TimeTrackerStore {
    deinit {
        pomodoroReconciliationTask?.cancel()
        scheduledSyncRefreshTask?.cancel()
    }

    /// Domain-store passthroughs: the facade keeps no array copies of its own.
    /// Reads forward to the owning domain store, so Observation tracks the
    /// domain store property as the dependency; refresh functions rebuild the
    /// derived facade indexes explicitly (see TimeTrackerStore+DomainRefreshes).
    var tasks: [TaskNode] {
        taskDomainStore.tasks
    }

    var taskCategories: [TaskCategory] {
        taskDomainStore.categories
    }

    var taskCategoryAssignments: [TaskCategoryAssignment] {
        taskDomainStore.categoryAssignments
    }

    var activeSegments: [TimeSegment] = []
    var pomodoroRuns: [PomodoroRun] = []
    @ObservationIgnored var pomodoroReconciliationTask: Task<Void, Never>?
    var countdownEvents: [CountdownEvent] = []
    var checklistItems: [ChecklistItem] {
        checklistDomainStore.items
    }

    var inboxItems: [InboxItem] {
        inboxDomainStore.items
    }

    /// Preference passthrough. The setter forwards the device-local optimistic
    /// mutations in Cloud preference commands to the domain store, keeping a
    /// single owner; the next preference refresh overwrites it either way.
    var preferences: AppPreferences {
        get { preferenceDomainStore.preferences }
        set { preferenceDomainStore.preferences = newValue }
    }

    var rollupDomainStore = RollupStore()
    /// Pure memo of analytics snapshots and day buckets. Readers key on
    /// `analyticsRevision`, which every invalidation bumps, so filling the
    /// memo from a view's `body` must not itself publish a change.
    @ObservationIgnored var analyticsDomainStore = AnalyticsStore()
    /// Snapshot loads still aggregating; see
    /// TimeTrackerStore+AnalyticsLoading.swift.
    @ObservationIgnored var analyticsSnapshotLoads:
        [AnalyticsSnapshotLoadKey: Task<AnalyticsSnapshot, Never>] = [:]
    var analyticsRevision: UInt = 0
    /// Set when a read-model refresh fails, so the next foreground reloads
    /// everything rather than catching up only on history it already read.
    @ObservationIgnored var needsFullRefresh = false
    /// Subtree-active-timer index cache; see TimeTrackerStore+TaskReadModels.swift.
    @ObservationIgnored var taskIDsWithActiveTimerInSubtreeCache:
        (taskRevision: UInt64, analyticsRevision: UInt, taskIDs: Set<UUID>)?
    /// Previous-timer cache; see TimeTrackerStore+LedgerReadModels.swift.
    @ObservationIgnored var previousTimerCache:
        (taskRevision: UInt64, analyticsRevision: UInt, validUntil: Date?, value: PreviousTimer?)?
    /// In-memory post-stop prompt shown in `TimerBarView` right after a local stop.
    var recentlyStoppedTimer: RecentlyStoppedTimer?
    /// Nil until a note is typed for it.
    @ObservationIgnored var recentlyStoppedDraftNote: String? {
        didSet {
            UnfinishedDrafts.stoppedNote = recentlyStoppedDraftNote.flatMap { text in
                recentlyStoppedTimer.map { .init(id: $0.segmentID, text: text) }
            }
        }
    }

    var selectedTaskID: UUID?
    /// The task chosen on the Focus page, which the menu command uses too. An
    /// earlier day of a daily task was meant as such; any other day moves on.
    var chosenFocusTask: FocusTaskChoice? = AppDefaults.value("focus.task") {
        didSet { AppDefaults.keep(chosenFocusTask, "focus.task") }
    }

    var chosenFocusPlanID: UUID? = AppDefaults.value("focus.plan") {
        didSet { AppDefaults.keep(chosenFocusPlanID, "focus.plan") }
    }

    struct FocusTaskChoice: Codable {
        let taskID: UUID
        let isEarlierDay: Bool
    }

    /// The task made last, which lists of tasks open and scroll to.
    var createdTaskID: UUID?
    var desktopDestination: DesktopDestination = .today

    /// Counts how often each page was asked to return to its start.
    var returnsToStart: [DesktopDestination: Int] = [:]
    /// The tasks open on each page, each one opened from the one before it.
    var openTaskPaths: [DesktopDestination: [UUID]] = [:]
    /// The day that the task opened last was chosen on.
    @ObservationIgnored var openedDay: String?
    var cloudAccountCheck: CloudAccountCheckResult?
    @ObservationIgnored var cloudAccountCheckRequestID: UUID?
    var lastSyncActivity: SyncActivityOutcome?
    enum DesktopDestination: String, CaseIterable, Identifiable {
        case today = "Today"
        case inbox = "Inbox"
        case tasks = "Tasks"
        case pomodoro = "Pomodoro"
        case analytics = "Analytics"

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .today: AppStrings.today
            case .inbox: AppStrings.inbox
            case .tasks: AppStrings.tasks
            case .pomodoro: AppStrings.focus
            case .analytics: AppStrings.analytics
            }
        }
    }

    var modelContext: ModelContext?
    var taskRepository: SwiftDataTaskRepository?
    var timeRepository: SwiftDataTimeTrackingRepository?
    var pomodoroRepository: SwiftDataPomodoroRepository?
    var taskDomainStore = TaskStore()
    var ledgerDomainStore = LedgerStore()
    var checklistDomainStore = ChecklistStore()
    var inboxDomainStore = InboxStore()
    var pageLineDomainStore = PageLineStore()
    var preferenceDomainStore = PreferenceStore()
    var syncObservers: [SyncNotificationObserverToken] = []
    @ObservationIgnored var storeMutationObserver: SyncNotificationObserverToken?
    var taskCategoryByID: [UUID: TaskCategory] = [:]
    var taskCategoryIDByRootTaskID: [UUID: UUID] = [:]
    var forecastEligibleTaskIDCache: Set<UUID> = []
    /// Single owner of the task lookups (`taskByID`, `childrenByParentID`,
    /// paths); the facade exposes them as read-through properties.
    var taskTreeIndexes = TaskTreeIndexes.empty
    var taskTreeReadIndex = TaskTreeReadIndex.empty
    var taskReadModelRevision: UInt64 = 0
    var pageLinesRevision: UInt64 = 0
    @ObservationIgnored var todayHeatmapRecurrenceProjection =
        TodayHeatmapRecurrenceProjection()
    var visibleTaskIDs: Set<UUID> = []
    var trackableTaskIDs: Set<UUID> = []
    /// Tasks that take time that has passed: also completed and archived ones.
    /// A repeating task takes it on the day the record starts.
    var recordableTaskIDs: Set<UUID> = []
    @ObservationIgnored var trackableTasksCache: (revision: UInt64, tasks: [TaskNode])?
    @ObservationIgnored var scheduledSyncRefreshTask: Task<Void, Never>?
    @ObservationIgnored var pendingSyncActivity: SyncActivityOutcome?
    /// A widget, the Watch, a Shortcut or `tt` started or stopped a timer.
    @ObservationIgnored var onOutsideTimerChange: (() -> Void)?
    @ObservationIgnored let remoteChangeHistory = RemoteChangeHistoryCursor()
}
