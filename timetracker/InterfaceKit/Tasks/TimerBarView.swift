import SnapKit
import UIKit

/// Persistent mini-player bar showing the running timer, an inline post-stop
/// note prompt, or a one-tap resume button for the previous timer.
///
/// One view serves both `UITabBarController.bottomAccessory` (compact shell)
/// and the floating glass pill in `SplitShellController` (wide shell).
final class TimerBarView: UIView, UITextFieldDelegate {
    private static let minimumPrimaryButtonWidth: CGFloat = 56
    private static let undoStopGap: CGFloat = 12
    private static let bodyVerticalInset: CGFloat = 6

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

    private var currentMode: TimerBarMode = .hidden
    private var isEditingNote = false
    private var isInlineLayout = false
    private var isSingleLineLayout = false
    private var isHistoryRefreshScheduled = false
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
            // The labels take their new font after this, and the height decides on one line or two.
            view.setNeedsLayout()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        if let undoManager = context.undoManager {
            for name: Notification.Name in [
                .NSUndoManagerDidCloseUndoGroup,
                .NSUndoManagerDidUndoChange,
                .NSUndoManagerDidRedoChange,
            ] {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleUndoManagerChange),
                    name: name,
                    object: undoManager
                )
            }
        }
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
            if currentMode.undoAction != nil {
                UndoToast.dismiss(in: window, onlyWithUndoButton: true)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLineLayout(force: false)
    }

    @objc private func handleDidBecomeActive() {
        TimerBarMode.finalizeExpiredPostStopIfNeeded(in: store, isEditingNote: isEditingNote, now: Date())
        refresh()
    }

    @objc private func handleUndoManagerChange() {
        // Coalesce undo-stack notifications onto the next turn so transient
        // redo-stack clearing has already finished before the bar resolves.
        guard isHistoryRefreshScheduled == false else { return }
        isHistoryRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isHistoryRefreshScheduled = false
            refresh()
        }
    }

    /// Reads observable store properties and updates the bar. Returns whether
    /// the bar should be shown in the shell.
    @discardableResult
    func refresh(now: Date = Date()) -> Bool {
        let mode = TimerBarMode.resolve(
            store: store,
            undoManager: context.undoManager ?? window?.undoManager,
            isEditingNote: isEditingNote,
            now: now
        )
        if case .recentlyStopped = mode {
            // Keep editing state intact while still in the same post-stop prompt.
        } else if isEditingNote {
            isEditingNote = false
            noteField.resignFirstResponder()
            onDidEndInlineEditing?()
        }

        currentMode = mode
        if mode.undoAction != nil {
            // Ensure at most one Undo button is on screen at a time.
            UndoToast.dismiss(in: window, onlyWithUndoButton: true)
        }
        applyCurrentMode(now: now)
        scheduleNextRefresh(for: mode, now: now)
        return mode != .hidden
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

        undoButton.accessibilityIdentifier = "timerBar.undo"
        undoButton.accessibilityLabel = AppStrings.localized("timerBar.undo")
        undoButton.toolTip = AppStrings.localized("timerBar.undo")
        undoButton.showsLargeContentViewer = true
        undoButton.scalesLargeContentImage = true
        undoButton.largeContentTitle = AppStrings.localized("timerBar.undo")
        // It may grow to its minimum width.
        undoButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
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

        // Keep a 12pt dead gap between Undo and Stop so a mis-tap near one
        // never triggers the other or opens the picker.
        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 0
        contentStack.addArrangedSubview(bodyContainer)
        contentStack.addArrangedSubview(undoButton)
        contentStack.addArrangedSubview(primaryButton)
        contentStack.setCustomSpacing(Self.undoStopGap, after: undoButton)
        addSubview(contentStack)

        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        bodyContainer.snp.makeConstraints { make in
            make.height.equalTo(contentStack)
        }
        undoButton.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(Theme.minimumTarget).priority(999)
            make.height.equalTo(contentStack).priority(999)
        }
        primaryButton.snp.makeConstraints { make in
            make.width.equalTo(Self.minimumPrimaryButtonWidth)
            make.height.equalTo(contentStack)
        }

        updateLineLayout(force: true)
    }

    private func updateLineLayout(force: Bool) {
        let inline = isInline
        let singleLine = usesSingleLineLayout
        guard force || singleLine != isSingleLineLayout || inline != isInlineLayout else { return }
        isInlineLayout = inline
        isSingleLineLayout = singleLine
        iconView.hide(when: singleLine)
        detailSpacer.hide(when: singleLine)
        textStack.axis = singleLine ? .horizontal : .vertical
        textStack.spacing = singleLine ? 8 : 1
        textStack.alignment = singleLine ? .center : .fill
        // In one line the title gives way to how many more run.
        detailLabel.setContentCompressionResistancePriority(singleLine ? .required : .defaultLow, for: .horizontal)
        configureUndoButton(singleLine: singleLine)
        applyCurrentMode()
    }

    private func configureUndoButton(singleLine: Bool) {
        var config = singleLine ? UIButton.Configuration.plain() : .tinted()
        config.cornerStyle = .capsule
        if singleLine {
            config.image = UIImage(systemName: "arrow.uturn.backward")
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            undoButton.largeContentImage = config.image
        } else {
            config.title = AppStrings.localized("timerBar.undo")
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = Theme.font(.caption1, weight: .semibold)
                return outgoing
            }
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            config.background.backgroundInsets = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
            undoButton.largeContentImage = nil
        }
        undoButton.configuration = config
    }

    private func applyCurrentMode(now: Date = Date()) {
        let singleLine = isSingleLineLayout
        switch currentMode {
        case .hidden:
            elapsedLabel.stop()
            undoButton.hide(when: true)
            noteField.hide(when: true)
            bodyControl.hide(when: false)
            bodyControl.accessibilityValueBlock = nil
            bodyControl.accessibilityValue = nil

        case let .running(running):
            let showsUndo = isInline == false && running.undoAction != nil
            let showsElapsed = (singleLine && showsUndo) == false
            let showsMore = running.otherRunningCount > 0

            bodyControl.hide(when: false)
            noteField.hide(when: true)
            iconView.configure(running.visual)
            iconView.hide(when: singleLine)
            titleLabel.text = running.title
            if showsElapsed {
                elapsedLabel.configure(startedAt: running.startedAt, endedAt: running.endsAt)
            } else {
                elapsedLabel.stop()
            }
            elapsedLabel.hide(when: showsElapsed == false)
            let stoppedTitle = running.stoppedTitle(in: store)
            undoButton.accessibilityValue = stoppedTitle
            if let stoppedTitle, singleLine == false {
                detailLabel.text = " · \(stoppedTitle)"
                detailLabel.hide(when: false)
            } else if showsMore {
                let more = String(format: AppStrings.localized("timerBar.moreRunningFormat"), running.otherRunningCount)
                detailLabel.text = singleLine ? " +\(running.otherRunningCount)" : " · \(more)"
                detailLabel.hide(when: false)
            } else {
                detailLabel.text = nil
                detailLabel.hide(when: true)
            }
            detailRow.hide(when: showsElapsed == false && showsMore == false)
            undoButton.hide(when: showsUndo == false)

            configurePrimaryButton(
                symbol: "stop.fill",
                tint: .systemRed,
                label: AppStrings.localized("timer.action.stop")
            )
            bodyControl.accessibilityLabel = running.title
            bodyControl.accessibilityValue = nil
            bodyControl.accessibilityValueBlock = {
                let elapsed = ElapsedTimeLabel.formattedText(startedAt: running.startedAt, endedAt: running.endsAt)
                if running.otherRunningCount > 0 {
                    let more = String(format: AppStrings.localized("timerBar.moreRunningFormat"), running.otherRunningCount)
                    return "\(elapsed), \(more)"
                }
                return elapsed
            }
            bodyControl.largeContentTitle = running.title
            bodyControl.largeContentImage = UIImage(systemName: running.visual.symbolName)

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
            noteField.placeholder = String(format: AppStrings.localized("timerBar.notePlaceholderFormat"), stopped.title)

            if isEditingNote {
                configurePrimaryButton(
                    symbol: "checkmark",
                    tint: UIColor(resource: .accent),
                    label: AppStrings.done
                )
            } else {
                configurePrimaryButton(
                    symbol: "play.fill",
                    tint: UIColor(resource: .accent),
                    label: String(format: AppStrings.localized("timerBar.resumeTitleFormat"), stopped.title)
                )
            }
            bodyControl.accessibilityLabel = stoppedTitle
            bodyControl.accessibilityValueBlock = nil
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
            bodyControl.accessibilityValue = nil
            bodyControl.accessibilityValueBlock = {
                previous.note ?? TimeDisplayFormatter.stoppedAgo(previous.endedAt, now: Date())
            }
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
        case .running, .idle:
            context.presentationRouter.present(.startTaskPicker)
        case .recentlyStopped:
            beginInlineEditing()
        }
    }

    private func handleUndoTap() {
        guard case let .running(running) = currentMode, let undoAction = running.undoAction else { return }
        TaskTimerButton.playFeedback()
        context.undoTimerChange(undoAction.change)
    }

    private func handlePrimaryTap() {
        TaskTimerButton.playFeedback()
        switch currentMode {
        case .hidden:
            break
        case let .running(running):
            guard let segment = store.activeSegments.first(where: { $0.id == running.segmentID }) else { return }
            context.toggleTimer(for: segment.taskID)
        case let .recentlyStopped(stopped):
            if isEditingNote {
                finishInlineEditing(save: true)
            } else {
                context.toggleTimer(for: stopped.taskID, movesToToday: true)
            }
        case let .idle(previous):
            context.toggleTimer(for: previous.taskID, movesToToday: true)
        }
    }

    // MARK: - Inline Note Editing

    private func beginInlineEditing() {
        guard isEditingNote == false, case let .recentlyStopped(stopped) = currentMode else { return }
        isEditingNote = true
        noteField.text = store.recentlyStoppedDraftNote ?? stopped.note
        onWillBeginInlineEditing?()
        applyCurrentMode()
        noteField.becomeFirstResponder()
    }

    private func finishInlineEditing(save: Bool) {
        let wasEditing = isEditingNote
        let stopped = store.stoppedTimerRecord
        isEditingNote = false
        if wasEditing {
            noteField.resignFirstResponder()
            if save {
                store.recentlyStoppedDraftNote = noteField.text ?? ""
            }
            onDidEndInlineEditing?()
        }
        let draft = store.recentlyStoppedDraftNote
        store.finishRecentlyStoppedTimer(saveDraft: false)
        if save, let stopped, let draft, UserText.note(draft) != stopped.note {
            let name = String(format: AppStrings.localized("undo.record.noteFormat"), stopped.title)
            context.performRecordChange(name: name) {
                try $0.setSegmentNote(stopped.segmentID, note: draft)
            }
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

    private func scheduleNextRefresh(for mode: TimerBarMode, now: Date) {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil

        if case .recentlyStopped = mode {
            // Handled by the timed wake below.
        } else if store.recentlyStoppedTimer != nil {
            // Finalize an expired or deleted post-stop prompt outside `updateProperties()`.
            scheduledRefresh = Task { @MainActor [weak self] in
                guard let self, Task.isCancelled == false else { return }
                TimerBarMode.finalizeExpiredPostStopIfNeeded(in: store, isEditingNote: isEditingNote, now: Date())
                refresh()
            }
            return
        }

        guard let wakeDate = mode.nextRefreshDate(isEditingNote: isEditingNote, now: now) else { return }
        let delay = max(0.05, wakeDate.timeIntervalSince(now))
        scheduledRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, Task.isCancelled == false else { return }
            TimerBarMode.finalizeExpiredPostStopIfNeeded(in: store, isEditingNote: isEditingNote, now: Date())
            refresh()
        }
    }
}
