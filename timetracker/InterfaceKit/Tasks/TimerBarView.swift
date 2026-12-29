import SnapKit
import UIKit

/// Persistent mini-player bar showing the running timer, an inline post-stop
/// note prompt, or a one-tap resume button for the previous timer.
///
/// One view serves both `UITabBarController.bottomAccessory` (compact shell)
/// and the floating glass pill in `SplitShellController` (wide shell).
final class TimerBarView: UIView, UITextFieldDelegate {
    private static let postStopTimeout: TimeInterval = 5 * 60
    private static let minimumPrimaryButtonWidth: CGFloat = 56
    private static let undoToPrimarySpacing: CGFloat = 12
    private static let bodyVerticalInset: CGFloat = 6

    private enum UndoAction: Equatable {
        case undoStart(segmentID: UUID, expiresAt: Date)
        case undoClassification(segmentID: UUID, expiresAt: Date)

        var expiresAt: Date {
            switch self {
            case let .undoStart(_, expiresAt), let .undoClassification(_, expiresAt):
                expiresAt
            }
        }
    }

    private enum Mode: Equatable {
        case hidden
        case running(
            segmentID: UUID,
            taskID: UUID,
            title: String,
            visual: TaskVisualPresentation,
            startedAt: Date,
            endsAt: Date?,
            otherRunningCount: Int,
            undoAction: UndoAction?
        )
        case recentlyStopped(RecentlyStoppedTimer)
        case idle(PreviousTimer)
    }

    /// Invoked right before the inline note field becomes first responder so
    /// the host shell can lift the bar above the keyboard.
    var onWillBeginInlineEditing: (() -> Void)?
    /// Invoked after the inline note field ends editing so the host shell can
    /// restore the bar to its resting position.
    var onDidEndInlineEditing: (() -> Void)?

    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }

    private let iconView = IconView(.title3)
    private let titleLabel = UILabel()
    private let elapsedLabel = ElapsedTimeLabel()
    private let detailLabel = UILabel()
    private let detailSpacer = UIView()
    private let detailRow = UIStackView()
    private let textStack = UIStackView()
    private let bodyControl = UIControl()
    private let noteField = UITextField()
    private let undoButton = UIButton(configuration: .tinted())
    private let primaryButton = UIButton(configuration: .plain())
    private let contentStack = UIStackView()

    private var currentMode: Mode = .hidden
    private var isEditingNote = false
    private var isSingleLineLayout = false
    private var scheduledRefresh: Task<Void, Never>?

    private var isInline: Bool {
        traitCollection.tabAccessoryEnvironment == .inline
    }

    private var usesSingleLineLayout: Bool {
        if isInline { return true }
        let systemCategory = window?.traitCollection.preferredContentSizeCategory
            ?? UIApplication.shared.preferredContentSizeCategory
        if systemCategory.isAccessibilityCategory { return true }
        guard bounds.height > 0 else { return false }
        let twoLineHeight = ceil(titleLabel.font.lineHeight + detailLabel.font.lineHeight)
            + 1 + Self.bodyVerticalInset * 2
        return twoLineHeight > bounds.height + 0.5
    }

    init(context: SceneContext) {
        self.context = context
        super.init(frame: .zero)
        // Cap inline growth so the single-row bar never clips titles into
        // illegibility; AX sizes get the full title via Large Content Viewer.
        maximumContentSizeCategory = .extraExtraExtraLarge
        accessibilityIdentifier = "timerBar.view"
        setUpViews()
        addInteraction(UILargeContentViewerInteraction())
        registerForTraitChanges([
            UITraitTabAccessoryEnvironment.self,
            UITraitPreferredContentSizeCategory.self,
        ]) { (view: Self, _) in
            view.updateLineLayout(force: true)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        scheduledRefresh?.cancel()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            updateLineLayout(force: false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLineLayout(force: false)
    }

    @objc private func handleDidBecomeActive() {
        finalizeExpiredPostStopIfNeeded(now: Date())
        refresh()
    }

    /// Reads observable store properties and updates the bar. Returns whether
    /// the bar should be shown in the shell.
    @discardableResult
    func refresh(now: Date = Date()) -> Bool {
        // Touch revisions so UIKit Observation tracks ledger/task changes.
        _ = store.analyticsRevision
        _ = store.taskReadModelRevision
        let activeSegments = store.activeSegments
        let recentlyStopped = store.recentlyStoppedTimer
        let recentlyClassified = store.recentlyClassifiedSegment
        let previousTimer = store.previousTimer

        let mode = resolveMode(
            activeSegments: activeSegments,
            recentlyStopped: recentlyStopped,
            recentlyClassified: recentlyClassified,
            previousTimer: previousTimer,
            now: now
        )
        let wasEditing = isEditingNote
        if case .recentlyStopped = mode {
            // Keep editing state intact while still in the same post-stop prompt.
        } else if wasEditing {
            isEditingNote = false
            noteField.resignFirstResponder()
            onDidEndInlineEditing?()
        }

        currentMode = mode
        applyCurrentMode(now: now)
        scheduleNextRefresh(for: mode, now: now)
        return mode != .hidden
    }

    // MARK: - Mode Resolution

    private func resolveMode(
        activeSegments: [TimeSegment],
        recentlyStopped: RecentlyStoppedTimer?,
        recentlyClassified: RecentlyClassifiedSegment?,
        previousTimer: PreviousTimer?,
        now: Date
    ) -> Mode {
        if let latest = activeSegments.first {
            let display = store.display(for: latest)
            let focusRun = store.focusRun(of: latest)
            let endsAt = focusRun?.phaseDeadline
            let isFocus = latest.source == .pomodoro || focusRun != nil
            let undoAction: UndoAction? = if let recentlyClassified,
                                             recentlyClassified.segmentID == latest.id,
                                             latest.taskID != TimeSession.unassignedTaskID,
                                             now.timeIntervalSince(recentlyClassified.classifiedAt) < TimerGoBackPolicy.undoWindow
            {
                .undoClassification(
                    segmentID: latest.id,
                    expiresAt: recentlyClassified.classifiedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            } else if TimerGoBackPolicy.canUndo(startedAt: latest.startedAt, isFocus: isFocus, now: now) {
                .undoStart(
                    segmentID: latest.id,
                    expiresAt: latest.startedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow)
                )
            } else {
                nil
            }
            return .running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                otherRunningCount: max(0, activeSegments.count - 1),
                undoAction: undoAction
            )
        }
        if let stopped = recentlyStopped,
           store.ledgerDomainStore.segment(for: stopped.segmentID) != nil,
           isEditingNote || now < stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout)
        {
            return .recentlyStopped(stopped)
        }
        if let previous = previousTimer {
            return .idle(previous)
        }
        return .hidden
    }

    // MARK: - View Setup

    private func setUpViews() {
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.font = Theme.font(.subheadline, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        elapsedLabel.font = Theme.font(.caption1, monospacedDigits: true)
        elapsedLabel.textColor = .secondaryLabel
        elapsedLabel.numberOfLines = 1
        elapsedLabel.setContentHuggingPriority(.required, for: .horizontal)
        elapsedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        detailLabel.font = Theme.font(.caption1)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        detailSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        detailRow.axis = .horizontal
        detailRow.alignment = .center
        detailRow.spacing = 0
        detailRow.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        detailRow.addArrangedSubview(elapsedLabel)
        detailRow.addArrangedSubview(detailLabel)
        detailRow.addArrangedSubview(detailSpacer)

        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.alignment = .fill
        textStack.isUserInteractionEnabled = false
        textStack.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(detailRow)

        let bodyInner = UIStackView(arrangedSubviews: [iconView, textStack])
        bodyInner.axis = .horizontal
        bodyInner.alignment = .center
        bodyInner.spacing = 10
        bodyInner.isUserInteractionEnabled = false
        bodyInner.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        bodyControl.accessibilityIdentifier = "timerBar.body"
        bodyControl.isAccessibilityElement = true
        bodyControl.accessibilityTraits = .button
        bodyControl.showsLargeContentViewer = true
        bodyControl.scalesLargeContentImage = true
        bodyControl.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        bodyControl.addSubview(bodyInner)
        bodyInner.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(14)
            make.trailing.equalToSuperview().inset(6)
            make.centerY.equalToSuperview()
            make.top.greaterThanOrEqualToSuperview().inset(Self.bodyVerticalInset).priority(.high)
            make.bottom.lessThanOrEqualToSuperview().inset(Self.bodyVerticalInset).priority(.high)
        }
        bodyControl.addAction(UIAction { [weak self] _ in self?.handleBodyTap() }, for: .touchUpInside)

        noteField.font = Theme.font(.subheadline)
        noteField.adjustsFontForContentSizeCategory = true
        noteField.textColor = .label
        noteField.placeholder = AppStrings.localized("timerBar.notePlaceholder")
        noteField.returnKeyType = .done
        noteField.clearButtonMode = .never
        noteField.borderStyle = .none
        noteField.delegate = self
        noteField.accessibilityIdentifier = "timerBar.noteField"
        noteField.isHidden = true
        noteField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            store.recentlyStoppedDraftNote = noteField.text ?? ""
        }, for: .editingChanged)

        var undoConfig = UIButton.Configuration.tinted()
        undoConfig.cornerStyle = .capsule
        undoConfig.title = AppStrings.localized("timerBar.undo")
        undoConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = Theme.font(.caption1, weight: .semibold)
            return outgoing
        }
        undoConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        // Visual pill stays compact while the button frame keeps a full 44pt+ hit target.
        undoConfig.background.backgroundInsets = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
        undoButton.configuration = undoConfig
        undoButton.accessibilityIdentifier = "timerBar.undo"
        undoButton.showsLargeContentViewer = true
        undoButton.largeContentTitle = AppStrings.localized("timerBar.undo")
        undoButton.setContentHuggingPriority(.required, for: .horizontal)
        undoButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        undoButton.addAction(UIAction { [weak self] _ in self?.handleUndoTap() }, for: .primaryActionTriggered)
        undoButton.isHidden = true

        var primaryConfig = UIButton.Configuration.plain()
        primaryConfig.contentInsets = .zero
        primaryConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        primaryButton.configuration = primaryConfig
        primaryButton.accessibilityIdentifier = "timerBar.primary"
        primaryButton.showsLargeContentViewer = true
        primaryButton.scalesLargeContentImage = true
        primaryButton.setContentHuggingPriority(.required, for: .horizontal)
        primaryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        primaryButton.addAction(UIAction { [weak self] _ in self?.handlePrimaryTap() }, for: .primaryActionTriggered)

        let bodyContainer = UIView()
        bodyContainer.addSubview(bodyControl)
        bodyContainer.addSubview(noteField)
        bodyControl.snp.makeConstraints { $0.edges.equalToSuperview() }
        noteField.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(14)
            make.trailing.equalToSuperview().inset(6)
            make.top.bottom.equalToSuperview().inset(4)
        }
        bodyContainer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        bodyContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 4
        contentStack.addArrangedSubview(bodyContainer)
        contentStack.addArrangedSubview(undoButton)
        contentStack.addArrangedSubview(primaryButton)
        contentStack.setCustomSpacing(Self.undoToPrimarySpacing, after: undoButton)
        addSubview(contentStack)

        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        bodyContainer.snp.makeConstraints { make in
            make.height.equalTo(contentStack)
        }
        undoButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget)
            make.height.equalTo(contentStack)
        }
        primaryButton.snp.makeConstraints { make in
            make.width.equalTo(Self.minimumPrimaryButtonWidth)
            make.height.equalTo(contentStack)
        }

        updateLineLayout(force: true)
    }

    private func updateLineLayout(force: Bool) {
        let singleLine = usesSingleLineLayout
        guard force || singleLine != isSingleLineLayout else { return }
        isSingleLineLayout = singleLine
        iconView.hide(when: singleLine)
        detailSpacer.hide(when: singleLine)
        textStack.axis = singleLine ? .horizontal : .vertical
        textStack.spacing = singleLine ? 8 : 1
        textStack.alignment = singleLine ? .center : .fill
        applyCurrentMode()
    }

    private func applyCurrentMode(now: Date = Date()) {
        let singleLine = isSingleLineLayout
        switch currentMode {
        case .hidden:
            elapsedLabel.stop()
            undoButton.hide(when: true)
            noteField.hide(when: true)
            bodyControl.hide(when: false)

        case let .running(_, _, title, visual, startedAt, endsAt, otherRunningCount, undoAction):
            bodyControl.hide(when: false)
            noteField.hide(when: true)
            iconView.configure(visual)
            iconView.hide(when: singleLine)
            titleLabel.text = title
            elapsedLabel.configure(startedAt: startedAt, endedAt: endsAt)
            elapsedLabel.hide(when: false)
            if singleLine == false, otherRunningCount > 0 {
                let more = String(format: AppStrings.localized("timerBar.moreRunningFormat"), otherRunningCount)
                detailLabel.text = " · \(more)"
                detailLabel.hide(when: false)
            } else {
                detailLabel.text = nil
                detailLabel.hide(when: true)
            }
            detailRow.hide(when: false)
            undoButton.hide(when: singleLine || undoAction == nil)

            configurePrimaryButton(
                symbol: "stop.fill",
                tint: .systemRed,
                label: AppStrings.localized("timer.action.stop")
            )
            bodyControl.accessibilityLabel = title
            bodyControl.accessibilityValue = elapsedLabel.text
            bodyControl.largeContentTitle = title
            bodyControl.largeContentImage = UIImage(systemName: visual.symbolName)

        case let .recentlyStopped(stopped):
            elapsedLabel.stop()
            undoButton.hide(when: true)
            iconView.configure(TaskVisualPresentation(iconName: stopped.iconName, colorHex: stopped.colorHex))
            iconView.hide(when: singleLine)

            let stoppedTitle = String(format: AppStrings.localized("timerBar.stoppedTitleFormat"), stopped.title)
            titleLabel.text = stoppedTitle
            elapsedLabel.hide(when: true)
            detailLabel.text = AppStrings.localized("timerBar.notePlaceholder")
            detailLabel.hide(when: singleLine)
            detailRow.hide(when: singleLine)

            bodyControl.hide(when: isEditingNote)
            noteField.hide(when: isEditingNote == false)

            if isEditingNote {
                configurePrimaryButton(
                    symbol: "checkmark",
                    tint: UIColor(resource: .accent),
                    label: AppStrings.done
                )
            } else {
                configurePrimaryButton(
                    symbol: "xmark",
                    tint: .secondaryLabel,
                    label: AppStrings.localized("timerBar.skip")
                )
            }
            bodyControl.accessibilityLabel = stoppedTitle
            bodyControl.accessibilityValue = AppStrings.localized("timerBar.notePlaceholder")
            bodyControl.largeContentTitle = stoppedTitle
            bodyControl.largeContentImage = UIImage(systemName: stopped.iconName)

        case let .idle(previous):
            elapsedLabel.stop()
            undoButton.hide(when: true)
            bodyControl.hide(when: false)
            noteField.hide(when: true)
            iconView.configure(TaskVisualPresentation(iconName: previous.iconName, colorHex: previous.colorHex))
            iconView.hide(when: singleLine)

            let resumeTitle = String(format: AppStrings.localized("timerBar.resumeTitleFormat"), previous.title)
            titleLabel.text = resumeTitle
            elapsedLabel.hide(when: true)
            let subtitle = previous.note ?? TimeDisplayFormatter.stoppedAgo(previous.endedAt, now: now)
            detailLabel.text = subtitle
            detailLabel.hide(when: singleLine)
            detailRow.hide(when: singleLine)

            configurePrimaryButton(
                symbol: "play.fill",
                tint: UIColor(resource: .accent),
                label: resumeTitle
            )
            bodyControl.accessibilityLabel = resumeTitle
            bodyControl.accessibilityValue = subtitle
            bodyControl.largeContentTitle = resumeTitle
            bodyControl.largeContentImage = UIImage(systemName: previous.iconName)
        }
    }

    private func configurePrimaryButton(symbol: String, tint: UIColor, label: String) {
        var config = primaryButton.configuration ?? .plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = tint
        primaryButton.configuration = config
        primaryButton.accessibilityLabel = label
        primaryButton.largeContentTitle = label
        primaryButton.largeContentImage = UIImage(systemName: symbol)
    }

    // MARK: - Actions

    private func handleBodyTap() {
        switch currentMode {
        case .hidden:
            break
        case let .running(segmentID, taskID, _, _, _, _, _, _):
            if taskID == TimeSession.unassignedTaskID {
                presentClassifyPicker(for: segmentID)
            } else {
                context.presentationRouter.present(.startTaskPicker)
            }
        case .recentlyStopped:
            beginInlineEditing()
        case .idle:
            context.presentationRouter.present(.startTaskPicker)
        }
    }

    private func handleUndoTap() {
        guard case let .running(_, _, _, _, _, _, _, undoAction?) = currentMode else { return }
        TaskTimerButton.playFeedback()
        switch undoAction {
        case let .undoStart(segmentID, _):
            context.feedbackRouter.perform {
                _ = try context.store.undoStart(segmentID: segmentID)
            }
        case let .undoClassification(segmentID, _):
            guard var draft = store.segmentEditorDraft(for: segmentID) else { return }
            draft.taskID = TimeSession.unassignedTaskID
            if context.feedbackRouter.perform({ try context.store.commitSegmentDraft(draft) }) != nil {
                store.recentlyClassifiedSegment = nil
            }
        }
    }

    private func handlePrimaryTap() {
        TaskTimerButton.playFeedback()
        switch currentMode {
        case .hidden:
            break
        case let .running(segmentID, _, _, _, _, _, _, _):
            guard let segment = store.activeSegments.first(where: { $0.id == segmentID }) else { return }
            context.stop(segment)
        case .recentlyStopped:
            finishInlineEditing(save: isEditingNote)
        case let .idle(previous):
            context.start(taskID: previous.taskID, movesToToday: true)
        }
    }

    private func presentClassifyPicker(for segmentID: UUID) {
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil,
            context: .classifyRunningSegment
        ) { [context] chosenTaskID in
            guard var draft = context.store.segmentEditorDraft(for: segmentID) else { return false }
            draft.taskID = chosenTaskID
            let committed = context.feedbackRouter.perform {
                try context.store.commitSegmentDraft(draft)
            } != nil
            if committed {
                context.store.recentlyClassifiedSegment = RecentlyClassifiedSegment(
                    segmentID: segmentID,
                    classifiedAt: Date()
                )
            }
            return committed
        }
    }

    // MARK: - Inline Note Editing

    private func beginInlineEditing() {
        guard isEditingNote == false else { return }
        isEditingNote = true
        noteField.text = store.recentlyStoppedDraftNote
        onWillBeginInlineEditing?()
        applyCurrentMode()
        noteField.becomeFirstResponder()
    }

    private func finishInlineEditing(save: Bool) {
        let wasEditing = isEditingNote
        isEditingNote = false
        if wasEditing {
            noteField.resignFirstResponder()
            if save {
                store.recentlyStoppedDraftNote = noteField.text ?? ""
            }
            onDidEndInlineEditing?()
        }
        store.finishRecentlyStoppedTimer(saveDraft: save)
        refresh()
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        finishInlineEditing(save: true)
        return false
    }

    func textFieldDidEndEditing(_: UITextField) {
        guard isEditingNote else { return }
        finishInlineEditing(save: true)
    }

    // MARK: - Timed Refresh

    private func finalizeExpiredPostStopIfNeeded(now: Date) {
        guard let stopped = store.recentlyStoppedTimer else { return }
        if store.ledgerDomainStore.segment(for: stopped.segmentID) == nil {
            store.finishRecentlyStoppedTimer(saveDraft: false)
        } else if isEditingNote == false, now >= stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout) {
            store.finishRecentlyStoppedTimer(saveDraft: true)
        }
    }

    private func scheduleNextRefresh(for mode: Mode, now: Date) {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil

        if case .recentlyStopped = mode {
            // Handled by the timed wake below.
        } else if store.recentlyStoppedTimer != nil {
            // Finalize an expired or deleted post-stop prompt outside `updateProperties()`.
            scheduledRefresh = Task { @MainActor [weak self] in
                guard let self, Task.isCancelled == false else { return }
                finalizeExpiredPostStopIfNeeded(now: Date())
                refresh()
            }
            return
        }

        let wakeDate: Date? = switch mode {
        case .hidden:
            nil
        case let .running(_, _, _, _, _, _, _, undoAction):
            undoAction?.expiresAt
        case let .recentlyStopped(stopped):
            isEditingNote ? nil : stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout)
        case let .idle(previous):
            previous.note == nil ? now.addingTimeInterval(60) : nil
        }
        guard let wakeDate else { return }
        let delay = max(0.05, wakeDate.timeIntervalSince(now))
        scheduledRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, Task.isCancelled == false else { return }
            finalizeExpiredPostStopIfNeeded(now: Date())
            refresh()
        }
    }
}
