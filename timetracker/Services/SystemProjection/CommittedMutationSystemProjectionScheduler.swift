import Foundation
import OSLog
import SwiftData

nonisolated enum CommittedMutationSystemProjectionSink:
    CaseIterable,
    Hashable,
    Sendable
{
    case widget
    case watch
    case liveActivity
    case notification

    /// The surfaces that display facts touched by `events`.
    static func sinks(showing events: Set<StoreDomainEvent>) -> Set<Self> {
        var sinks: Set<Self> = []
        for event in events {
            switch event {
            case .tasksChanged,
                 .ledgerChanged,
                 .pomodoroChanged,
                 .fullSync:
                return Set(allCases)
            case .preferenceChanged, .pageLinesChanged:
                sinks.formUnion([.widget, .watch])
            case .checklistChanged,
                 .countdownChanged,
                 .inboxChanged:
                break
            }
        }
        return sinks
    }
}

/// Projects committed store facts to the Widget, Watch, Live Activity and the
/// notification at the end of a Pomodoro phase, without making a durable mutation wait for their I/O.
///
/// Requests only mark sinks dirty. One drain task reads the committed store
/// once per pass and publishes to every sink that was dirty when the pass
/// began, so a burst of mutations collapses into one read. A failure blocks
/// neither the other sinks nor the command; the next change publishes again.
@MainActor
final class CommittedMutationSystemProjectionScheduler {
    private static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "CommittedMutationProjection"
    )
    private static let widgetWriter = WidgetSnapshotProjectionWriter()

    /// Shared by every scene and system action.
    static let shared = CommittedMutationSystemProjectionScheduler()

    private var dirtySinks: Set<CommittedMutationSystemProjectionSink> = []
    private var drainTask: Task<Void, Never>?
    /// Until when the newest change was offered to undo.
    private var latestUndo = Date.distantPast

    func enqueue(
        events: Set<StoreDomainEvent>,
        forcedSinks: Set<CommittedMutationSystemProjectionSink> = []
    ) {
        let sinks = CommittedMutationSystemProjectionSink
            .sinks(showing: events)
            .union(forcedSinks)
        guard sinks.isEmpty == false else { return }
        dirtySinks.formUnion(sinks)
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        while dirtySinks.isEmpty == false {
            let sinks = dirtySinks
            dirtySinks.removeAll()
            await PerformanceSignpost.interval("mutation.systemProjections") {
                await project(to: sinks)
            }
        }
        drainTask = nil
    }

    private func project(
        to sinks: Set<CommittedMutationSystemProjectionSink>
    ) async {
        let materialization: CommittedMutationSystemProjectionMaterialization
        do {
            materialization = try await Self.materializeCommittedFacts(AppModelContainerFactory.shared, latestUndo: latestUndo)
            latestUndo = max(latestUndo, materialization.widgetSnapshot.undo?.until ?? .distantPast)
        } catch {
            Self.logger.error(
                "System projection read failed: \(error.localizedDescription, privacy: .public)"
            )
            return
        }
        for sink in CommittedMutationSystemProjectionSink.allCases
            where sinks.contains(sink)
        {
            do {
                try await Self.publish(sink, materialization)
            } catch {
                Self.logger.error(
                    "System projection publish failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// A model actor created on the main actor reads on the main thread, so
    /// the materializer is created off it.
    @concurrent
    private nonisolated static func materializeCommittedFacts(
        _ container: ModelContainer,
        latestUndo: Date
    ) async throws -> CommittedMutationSystemProjectionMaterialization {
        try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: container
        )
        .materialize(now: Date(), latestUndo: latestUndo)
    }

    private static func publish(
        _ sink: CommittedMutationSystemProjectionSink,
        _ materialization: CommittedMutationSystemProjectionMaterialization
    ) async throws {
        switch sink {
        case .widget:
            // Projection failures never surface as command failures.
            try await widgetWriter.save(materialization.widgetSnapshot)
        case .watch:
            try WatchConnectivityBridge.shared.send(materialization.watchSnapshot)
        case .liveActivity:
            await publishLiveActivity(materialization.liveActivity)
        case .notification:
            // A test must not ask for permission.
            guard AppRuntimeEnvironment.isTestHost == false else { return }
            try await PomodoroPhaseNotification.schedule(materialization.phaseEnd)
            try await TaskReminderNotification.schedule(materialization.taskReminders)
        }
    }

    private static func publishLiveActivity(
        _ projection: CommittedMutationLiveActivityProjection
    ) async {
        #if !targetEnvironment(macCatalyst)
        await LiveActivityCoordinator.shared.apply(projection)
        #else
        _ = projection
        #endif
    }
}
