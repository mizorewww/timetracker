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
            showsUndo: Bool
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
    private let detailRow = UIStackView()
    private let textStack = UIStackView()
    private let bodyControl = UIControl()
    private let noteField = UITextField()
    private let undoButton = UIButton(configuration: .tinted())
    private let primaryButton = UIButton(configuration: .plain())
    private let contentStack = UIStackView()

    private var currentMode: Mode = .hidden
    private var isEditingNote = false
    private var scheduledRefresh: Task<Void, Never>?

    private var isInline: Bool {
        traitCollection.tabAccessoryEnvironment == .inline
    }

    var isVisible: Bool {
        currentMode != .hidden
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
            view.applyLayoutForTraits()
            view.applyCurrentMode()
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

    @objc private func handleDidBecomeActive() {
        refresh()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: isInline ? 44 : 54)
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
        let previousTimer = store.previousTimer

        let mode = resolveMode(
            activeSegments: activeSegments,
            recentlyStopped: recentlyStopped,
            previousTimer: previousTimer,
            now: now
        )
        let wasEditing = isEditingNote
        if case .recentlyStopped = mode {
            // Keep editing state intact while still in the same post-stop prompt.
        } else if wasEditing {
            isEditingNote = false
            store.isEditingRecentlyStoppedNote = false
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
        previousTimer: PreviousTimer?,
        now: Date
    ) -> Mode {
        if let latest = activeSegments.last {
            let display = store.display(for: latest)
            let endsAt = store.focusRun(of: latest)?.phaseDeadline
            let showsUndo = TimerGoBackPolicy.mode(latestActiveStartedAt: latest.startedAt, now: now) == .undo
            return .running(
                segmentID: latest.id,
                taskID: latest.taskID,
                title: display.title,
                visual: display.visual,
                startedAt: latest.startedAt,
                endsAt: endsAt,
                otherRunningCount: max(0, activeSegments.count - 1),
                showsUndo: showsUndo
            )
        }
        if let stopped = recentlyStopped {
            if store.ledgerDomainStore.segment(for: stopped.segmentID) == nil {
                store.finishRecentlyStoppedTimer(saveDraft: false)
            } else if isEditingNote == false, now >= stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout) {
                store.finishRecentlyStoppedTimer(saveDraft: true)
            } else {
                return .recentlyStopped(stopped)
            }
        }
        if let previous = previousTimer ?? store.previousTimer {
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

        let detailSpacer = UIView()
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
            make.top.bottom.equalToSuperview().inset(6)
        }
        bodyControl.addAction(UIAction { [weak self] _ in self?.handleBodyTap() }, for: .touchUpInside)

        noteField.font = Theme.font(.subheadline)
        noteField.adjustsFontForContentSizeCategory = true
        noteField.textColor = .label
        noteField.placeholder = AppStrings.localized("timerBar.notePlaceholder")
        noteField.returnKeyType = .done
        noteField.clearButtonMode = .whileEditing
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
        addSubview(contentStack)

        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.greaterThanOrEqualTo(44)
        }
        bodyContainer.snp.makeConstraints { make in
            make.height.equalTo(contentStack)
        }
        primaryButton.snp.makeConstraints { make in
            make.width.equalTo(Self.minimumPrimaryButtonWidth)
            make.height.equalTo(contentStack)
        }

        applyLayoutForTraits()
    }

    private func applyLayoutForTraits() {
        let inline = isInline
        iconView.hide(when: inline)
        textStack.axis = inline ? .horizontal : .vertical
        textStack.spacing = inline ? 8 : 1
        textStack.alignment = inline ? .center : .fill
        invalidateIntrinsicContentSize()
    }

    private func applyCurrentMode(now: Date = Date()) {
        let inline = isInline
        switch currentMode {
        case .hidden:
            elapsedLabel.stop()
            undoButton.hide(when: true)
            noteField.hide(when: true)
            bodyControl.hide(when: false)

        case let .running(_, _, title, visual, startedAt, endsAt, otherRunningCount, showsUndo):
            bodyControl.hide(when: false)
            noteField.hide(when: true)
            iconView.configure(visual)
            iconView.hide(when: inline)
            titleLabel.text = title
            elapsedLabel.configure(startedAt: startedAt, endedAt: endsAt)
            elapsedLabel.hide(when: false)
            if inline == false, otherRunningCount > 0 {
                let more = String(format: AppStrings.localized("timerBar.moreRunningFormat"), otherRunningCount)
                detailLabel.text = " · \(more)"
                detailLabel.hide(when: false)
            } else {
                detailLabel.text = nil
                detailLabel.hide(when: true)
            }
            detailRow.hide(when: false)
            undoButton.hide(when: inline || showsUndo == false)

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
            iconView.hide(when: inline)

            let stoppedTitle = String(format: AppStrings.localized("timerBar.stoppedTitleFormat"), stopped.title)
            titleLabel.text = stoppedTitle
            elapsedLabel.hide(when: true)
            detailLabel.text = AppStrings.localized("timerBar.notePlaceholder")
            detailLabel.hide(when: inline)
            detailRow.hide(when: inline)

            bodyControl.hide(when: isEditingNote)
            noteField.hide(when: isEditingNote == false)

            configurePrimaryButton(
                symbol: "xmark",
                tint: .secondaryLabel,
                label: AppStrings.localized("timerBar.skip")
            )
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
            iconView.hide(when: inline)

            let resumeTitle = String(format: AppStrings.localized("timerBar.resumeTitleFormat"), previous.title)
            titleLabel.text = resumeTitle
            elapsedLabel.hide(when: true)
            let subtitle = previous.note ?? TimeDisplayFormatter.stoppedAgo(previous.endedAt, now: now)
            detailLabel.text = subtitle
            detailLabel.hide(when: inline)
            detailRow.hide(when: inline)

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
        case let .recentlyStopped(stopped):
            beginInlineEditing(for: stopped)
        case .idle:
            context.presentationRouter.present(.startTaskPicker)
        }
    }

    private func handleUndoTap() {
        TaskTimerButton.playFeedback()
        context.feedbackRouter.perform {
            _ = try context.store.goBack()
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
            finishInlineEditing(save: false)
        case .idle:
            context.feedbackRouter.perform {
                _ = try context.store.goBack()
            }
        }
    }

    private func presentClassifyPicker(for segmentID: UUID) {
        context.presentationRouter.presentSingleTaskPicker(
            selectedTaskID: nil,
            context: .timeRecord
        ) { [context] chosenTaskID in
            guard var draft = context.store.segmentEditorDraft(for: segmentID) else { return false }
            draft.taskID = chosenTaskID
            return context.feedbackRouter.perform {
                try context.store.commitSegmentDraft(draft)
            } != nil
        }
    }

    // MARK: - Inline Note Editing

    private func beginInlineEditing(for _: RecentlyStoppedTimer) {
        guard isEditingNote == false else { return }
        isEditingNote = true
        store.isEditingRecentlyStoppedNote = true
        noteField.text = store.recentlyStoppedDraftNote
        onWillBeginInlineEditing?()
        applyCurrentMode()
        noteField.becomeFirstResponder()
    }

    private func finishInlineEditing(save: Bool) {
        let wasEditing = isEditingNote
        isEditingNote = false
        store.isEditingRecentlyStoppedNote = false
        store.finishRecentlyStoppedTimer(saveDraft: save)
        if wasEditing {
            noteField.resignFirstResponder()
            onDidEndInlineEditing?()
        }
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

    private func scheduleNextRefresh(for mode: Mode, now: Date) {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil

        let wakeDate: Date? = switch mode {
        case .hidden:
            nil
        case let .running(_, _, _, _, startedAt, _, _, showsUndo):
            showsUndo ? startedAt.addingTimeInterval(TimerGoBackPolicy.undoWindow) : nil
        case let .recentlyStopped(stopped):
            isEditingNote ? nil : stopped.stoppedAt.addingTimeInterval(Self.postStopTimeout)
        case let .idle(previous):
            previous.note == nil ? now.addingTimeInterval(60) : nil
        }
        guard let wakeDate else { return }
        let delay = max(0.05, wakeDate.timeIntervalSince(now))
        scheduledRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard Task.isCancelled == false else { return }
            self?.refresh()
        }
    }
}
