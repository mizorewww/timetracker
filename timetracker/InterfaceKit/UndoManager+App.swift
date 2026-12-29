import Foundation

extension UndoManager.UserInfoKey {
    static let recordedAt = Self(rawValue: "timetracker.undo.recordedAt")
    static let timerChange = Self(rawValue: "timetracker.undo.timerChange")
    static let classifiedSegmentID = Self(rawValue: "timetracker.undo.classifiedSegmentID")
    static let retainedOwner = Self(rawValue: "timetracker.undo.retainedOwner")
}

/// Target token for expiring actions so `removeAllActions(withTarget:)` drops
/// a single timer or classification step without disturbing the rest of the stack.
private final class ExpiringUndoToken {}

extension Notification.Name {
    /// A named step was undone or redone by ⌘Z or a shake. `userInfo` has its `name` and `isRedo`.
    static let undoManagerDidApplyNamedStep = Self("timetracker.undo.didApplyNamedStep")
}

@MainActor
extension UndoManager {
    private static var isSilenced = false

    /// Runs `body` without presenting an "Undid / Redid" notice banner.
    func performWithoutFeedback(_ body: () -> Void) {
        let previous = Self.isSilenced
        Self.isSilenced = true
        defer { Self.isSilenced = previous }
        body()
    }

    var topRecordedAt: Date? {
        canUndo ? undoActionUserInfoValue(forKey: .recordedAt) as? Date : nil
    }

    var topTimerChange: TimerChange? {
        canUndo ? undoActionUserInfoValue(forKey: .timerChange) as? TimerChange : nil
    }

    var topClassifiedSegmentID: UUID? {
        canUndo ? undoActionUserInfoValue(forKey: .classifiedSegmentID) as? UUID : nil
    }

    var topRetainedOwner: AnyObject? {
        guard canUndo, let value = undoActionUserInfoValue(forKey: .retainedOwner) else { return nil }
        return value as AnyObject
    }

    /// Single registration entry point for the window's undo history.
    /// Registration stays disabled outside this call so system typing/paste never leak in.
    @discardableResult
    func record(
        name: String? = nil,
        owner: AnyObject,
        timerChange: TimerChange? = nil,
        classifiedSegmentID: UUID? = nil,
        retainOwner: Bool = false,
        at now: Date = Date(),
        handler: @escaping () -> Bool
    ) -> AnyObject {
        let isExpiring = timerChange != nil || classifiedSegmentID != nil
        let target: AnyObject = isExpiring ? ExpiringUndoToken() : owner

        let wasDisabled = isUndoRegistrationEnabled == false
        let manualGroup = groupsByEvent == false
        if wasDisabled { enableUndoRegistration() }
        if manualGroup { beginUndoGrouping() }

        registerUndo(withTarget: target) { [weak self] _ in
            guard let self else { return }
            let wasRedo = isRedoing
            let succeeded = handler()
            if succeeded, Self.isSilenced == false, let name {
                NotificationCenter.default.post(
                    name: .undoManagerDidApplyNamedStep, object: self, userInfo: ["name": name, "isRedo": wasRedo]
                )
            }
        }
        if let name { setActionName(name) }
        setActionUserInfoValue(now, forKey: .recordedAt)
        if let timerChange {
            setActionUserInfoValue(timerChange, forKey: .timerChange)
        }
        if let classifiedSegmentID {
            setActionUserInfoValue(classifiedSegmentID, forKey: .classifiedSegmentID)
        }
        if isExpiring || retainOwner {
            // UndoManager does not retain its target; userInfo keeps transient targets
            // alive for the exact lifetime of this undo group.
            setActionUserInfoValue(target, forKey: .retainedOwner)
        }

        if manualGroup { endUndoGrouping() }
        if wasDisabled { disableUndoRegistration() }

        if isExpiring {
            scheduleExpiration(for: target, recordedAt: now)
        }
        return target
    }

    /// Drops expired or superseded timer/classification entries from the top of the
    /// undo stack so Cmd+Z and shake never land on a no-op step.
    func pruneStaleTimerActions(using store: TimeTrackerStore, now: Date = Date()) {
        while canUndo {
            if let change = topTimerChange {
                let isValid = store.isLatestTimerChange(change, at: now)
                guard isValid == false, let token = topRetainedOwner else { break }
                removeAllActions(withTarget: token)
            } else if let segmentID = topClassifiedSegmentID {
                let isValid = topRecordedAt.map { TimerGoBackPolicy.canUndo(startedAt: $0, now: now) } == true
                    && store.activeSegments.contains(where: { $0.id == segmentID && $0.taskID != TimeSession.unassignedTaskID })
                guard isValid == false, let token = topRetainedOwner else { break }
                removeAllActions(withTarget: token)
            } else {
                break
            }
        }
    }

    private func scheduleExpiration(for token: AnyObject, recordedAt: Date) {
        let delay = recordedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow).timeIntervalSinceNow
        guard delay > 0 else {
            removeAllActions(withTarget: token)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            self?.removeAllActions(withTarget: token)
        }
    }
}

@MainActor
extension SceneContext {
    /// Checks something off, or on again. Undo and redo write back the times
    /// from before.
    @discardableResult
    func setCompletionWithUndo(
        isCompleted: Bool,
        apply: (TimeTrackerStore) throws -> CompletionChange
    ) -> Bool {
        guard let change = feedbackRouter.perform({ try apply(store) }) else { return false }
        undoManager?.record(
            name: AppStrings.localized(isCompleted ? "task.action.complete" : "task.action.reopen"),
            owner: store
        ) {
            setCompletionWithUndo(isCompleted: isCompleted) { try $0.restoreCompletion(change) }
        }
        return true
    }
}
