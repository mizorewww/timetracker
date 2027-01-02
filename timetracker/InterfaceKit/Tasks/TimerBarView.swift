import SnapKit
import UIKit

/// Persistent mini-player bar showing the running timer, an inline post-stop
/// note prompt, or a one-tap resume button for the previous timer.
///
/// One view serves both `UITabBarController.bottomAccessory` (compact shell)
/// and the floating glass pill in `SplitShellController` (wide shell).
final class TimerBarView: UIView, UITextFieldDelegate {
    private static let minimumPrimaryButtonWidth: CGFloat = 56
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
    /// What the detail says where the name leaves room for it, and where not.
    private var detailTexts: [String] = []
    private let detailSpacer = UIView()
    private let detailRow = UIStackView()
    private let textStack = UIStackView()
    private let bodyControl = UIControl()
    private let noteTitleLabel = UILabel()
    private let noteField = UITextField()
    private lazy var noteStack = UIStackView(arrangedSubviews: [noteTitleLabel, noteField])
    private let primaryButton = UIButton(configuration: .plain())
    private let contentStack = UIStackView()

    private var currentMode: TimerBarMode = .hidden
    /// The record whose note is in `noteField`, and what it was. However late a text arrives, it is for that one.
    private var noted: (recordID: UUID, note: String)?
    private var isInlineLayout = false
    private var isSingleLineLayout = false
    private var scheduledRefresh: Task<Void, Never>?

    private var isInline: Bool {
        traitCollection.tabAccessoryEnvironment == .inline
    }

    /// Before the limit of this view.
    private var isAccessibilitySize: Bool {
        (window?.traitCollection.preferredContentSizeCategory ?? UIApplication.shared.preferredContentSizeCategory)
            .isAccessibilityCategory
    }

    private var usesSingleLineLayout: Bool {
        if isInline || isAccessibilitySize { return true }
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
        if window != nil { updateLineLayout(force: false) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLineLayout(force: false)
        fitDetail()
    }

    @objc private func handleDidBecomeActive() {
        if noted == nil, store.recentlyStoppedTimer?.isOver == true {
            store.recentlyStoppedTimer = nil
        }
        refresh()
    }

    /// Reads observable store properties and updates the bar. Returns whether
    /// the bar should be shown in the shell.
    @discardableResult
    func refresh(now: Date = Date()) -> Bool {
        let mode = TimerBarMode.resolve(store: store)
        currentMode = mode
        applyCurrentMode(now: now)
        scheduleNextRefresh(for: mode)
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
        noteTitleLabel.font = Theme.font(.caption1)
        noteTitleLabel.textColor = .secondaryLabel
        noteTitleLabel.adjustsFontForContentSizeCategory = true
        noteStack.axis = .vertical
        noteStack.isHidden = true
        noteField.addAction(UIAction { [weak self] _ in
            guard let self, let noted else { return }
            UnfinishedDrafts.stoppedNote = .init(id: noted.recordID, text: noteField.text ?? "")
        }, for: .editingChanged)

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
        bodyContainer.addSubview(noteStack)
        bodyControl.snp.makeConstraints { $0.edges.equalToSuperview() }
        noteStack.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(14)
            make.trailing.equalToSuperview().inset(6)
            make.top.bottom.equalToSuperview().inset(6)
        }
        bodyContainer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        bodyContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 0
        contentStack.addArrangedSubview(bodyContainer)
        contentStack.addArrangedSubview(primaryButton)
        addSubview(contentStack)

        contentStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
            make.height.greaterThanOrEqualTo(Theme.minimumTarget)
        }
        bodyContainer.snp.makeConstraints { make in
            make.height.equalTo(contentStack)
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
        detailLabel.setContentCompressionResistancePriority(singleLine ? .required : .defaultLow, for: .horizontal)
        applyCurrentMode()
    }

    private func applyCurrentMode(now: Date = Date()) {
        let singleLine = isSingleLineLayout
        switch currentMode {
        case .hidden:
            elapsedLabel.stop()
            noteStack.hide(when: true)
            bodyControl.hide(when: false)
            bodyControl.accessibilityValueBlock = nil
            bodyControl.accessibilityValue = nil

        case let .running(running):
            let others = running.otherRunningCount
            let details = [running.dayDetail, running.phase?.nameAndRound, others > 0 ? TimersText.more(others) : nil].compactMap(\.self)
            let shortDetails = [running.day, running.phase?.name, others > 0 ? TimersText.moreShort(others) : nil].compactMap(\.self)

            bodyControl.hide(when: false)
            noteStack.hide(when: true)
            iconView.configure(running.visual)
            iconView.hide(when: singleLine)
            titleLabel.text = running.title
            elapsedLabel.configure(startedAt: running.startedAt, endedAt: running.endsAt)
            // Which timer Stop ends comes first where there is no room for more.
            elapsedLabel.hide(when: isInline && isAccessibilitySize)
            let hidesElapsed = elapsedLabel.isHidden
            let text = { (details: [String]) in (hidesElapsed || details.isEmpty ? details : [""] + details).joined(separator: " · ") }
            showDetail(
                singleLine
                    ? (0 ... shortDetails.count).reversed().map { text(Array(shortDetails.prefix($0))) }
                    : [text(details)]
            )
            detailRow.hide(when: false)

            configurePrimaryButton(
                symbol: "stop.fill",
                tint: .systemRed,
                label: String(format: AppStrings.localized("timer.action.stopTaskFormat"), running.title)
            )
            bodyControl.accessibilityLabel = running.title
            bodyControl.accessibilityValue = nil
            bodyControl.accessibilityValueBlock = {
                ([ElapsedTimeLabel.formattedText(startedAt: running.startedAt, endedAt: running.endsAt)] + details).joined(separator: ", ")
            }
            bodyControl.largeContentTitle = running.title
            bodyControl.largeContentImage = UIImage(systemName: running.visual.symbolName)

        case let .recentlyStopped(stopped, canResume):
            elapsedLabel.stop()
            iconView.configure(TaskVisualPresentation(iconName: stopped.iconName, colorHex: stopped.colorHex))
            iconView.hide(when: singleLine)

            let stoppedTitle = String(format: AppStrings.localized("timerBar.stoppedTitleFormat"), stopped.title)
            // The name has the line to itself.
            titleLabel.text = stopped.title
            elapsedLabel.hide(when: true)
            showDetail([AppStrings.localized(singleLine ? "timerBar.stoppedShort" : "timerBar.stoppedNotePlaceholder")])
            detailRow.hide(when: false)

            let isEditingNote = noted?.recordID == stopped.segmentID
            bodyControl.hide(when: isEditingNote)
            noteStack.hide(when: isEditingNote == false)
            noteTitleLabel.text = stopped.title
            noteField.placeholder = AppStrings.localized("timerBar.notePlaceholder")
            noteField.accessibilityLabel = stopped.title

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
            primaryButton.hide(when: isEditingNote == false && canResume == false)
            bodyControl.accessibilityLabel = stoppedTitle
            bodyControl.accessibilityValueBlock = nil
            bodyControl.accessibilityValue = AppStrings.localized("timerBar.stoppedNotePlaceholder")
            bodyControl.largeContentTitle = stoppedTitle
            bodyControl.largeContentImage = UIImage(systemName: stopped.iconName)

        case let .idle(previous, phase):
            elapsedLabel.stop()
            bodyControl.hide(when: false)
            noteStack.hide(when: true)
            iconView.configure(TaskVisualPresentation(iconName: previous.iconName, colorHex: previous.colorHex))
            iconView.hide(when: singleLine)

            let resumeTitle = String(format: AppStrings.localized("timerBar.resumeTitleFormat"), previous.title)
            titleLabel.text = singleLine ? [phase?.name, resumeTitle].compactMap(\.self).joined(separator: " · ") : resumeTitle
            elapsedLabel.hide(when: true)
            let subtitle = phase?.nameAndRound ?? previous.detail(at: now)
            showDetail([singleLine ? "" : subtitle])
            detailRow.hide(when: singleLine)

            configurePrimaryButton(
                symbol: "play.fill",
                tint: UIColor(resource: .accent),
                label: resumeTitle
            )
            bodyControl.accessibilityLabel = resumeTitle
            bodyControl.accessibilityValue = nil
            bodyControl.accessibilityValueBlock = { phase?.nameAndRound ?? previous.detail(at: Date()) }
            bodyControl.largeContentTitle = resumeTitle
            bodyControl.largeContentImage = UIImage(systemName: previous.iconName)
        }
    }

    private func showDetail(_ texts: [String]) {
        detailTexts = texts
        fitDetail()
    }

    private func fitDetail() {
        let other = elapsedLabel.isHidden ? 0 : elapsedLabel.intrinsicContentSize.width
        let room = textStack.bounds.width - titleLabel.intrinsicContentSize.width - textStack.spacing - other
        let text = detailTexts.first {
            ($0 as NSString).size(withAttributes: [.font: detailLabel.font as Any]).width <= room
        } ?? detailTexts.last
        guard detailLabel.text != text else { return }
        detailLabel.text = text
        detailLabel.hide(when: text?.isEmpty != false)
    }

    private func configurePrimaryButton(symbol: String, tint: UIColor, label: String) {
        var config = primaryButton.configuration ?? .plain()
        config.image = UIImage(systemName: symbol)
        config.baseForegroundColor = tint
        primaryButton.configuration = config
        primaryButton.hide(when: false)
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

    private func handlePrimaryTap() {
        TaskTimerButton.playFeedback()
        switch currentMode {
        case .hidden:
            break
        case let .running(running):
            guard let segment = store.activeSegments.first(where: { $0.id == running.segmentID }) else { return }
            context.toggleTimer(for: segment.taskID)
        case let .recentlyStopped(stopped, _):
            if noted != nil {
                finishNote()
            } else {
                context.toggleTimer(for: stopped.taskID)
            }
        case let .idle(previous, phase):
            if phase != nil, let run = store.activePomodoroRun {
                context.startNextRound(of: run, name: AppStrings.localized("pomodoro.startNextFocus"))
            } else {
                context.toggleTimer(for: previous.taskID)
            }
        }
    }

    // MARK: - Inline Note Editing

    private func beginInlineEditing() {
        guard noted == nil, case let .recentlyStopped(stopped, _) = currentMode else { return }
        noted = (stopped.segmentID, stopped.note ?? "")
        noteField.text = stopped.note
        onWillBeginInlineEditing?()
        applyCurrentMode()
        noteField.becomeFirstResponder()
    }

    private func finishNote() {
        noteField.resignFirstResponder()
        keepNote()
    }

    /// An input method has handed over what it was composing by now.
    private func keepNote() {
        guard let noted else { return }
        self.noted = nil
        let note = noteField.text ?? ""
        if UnfinishedDrafts.stoppedNote?.id == noted.recordID { UnfinishedDrafts.stoppedNote = nil }
        if store.recentlyStoppedTimer?.segmentID == noted.recordID { store.recentlyStoppedTimer = nil }
        onDidEndInlineEditing?()
        if note != noted.note { context.saveNote(.init(id: noted.recordID, text: note)) }
        refresh()
    }

    /// UIKit gives the focus back when an alert closes, also once the note is finished.
    func textFieldShouldBeginEditing(_: UITextField) -> Bool {
        noted != nil
    }

    func textFieldShouldReturn(_: UITextField) -> Bool {
        finishNote()
        return false
    }

    func textFieldDidEndEditing(_: UITextField) {
        keepNote()
    }

    // MARK: - Timed Refresh

    private func scheduleNextRefresh(for mode: TimerBarMode) {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil

        let stoppedID: UUID? = if case let .recentlyStopped(stopped, _) = mode { stopped.segmentID } else { nil }
        let isStoppedTimerGone = [store.recentlyStoppedTimer?.segmentID, noted?.recordID].contains { $0 != nil && $0 != stoppedID }
        let showsAge = if case let .idle(previous, phase) = mode { phase != nil || previous.note == nil } else { false }
        guard isStoppedTimerGone || showsAge else { return }
        scheduledRefresh = Task { @MainActor [weak self] in
            // A prompt that another timer or a deletion took the place of ends at once, but outside `updateProperties()`.
            if isStoppedTimerGone == false { try? await Task.sleep(for: .seconds(60)) }
            guard let self, Task.isCancelled == false else { return }
            if isStoppedTimerGone {
                finishNote()
                if store.recentlyStoppedTimer?.segmentID != stoppedID { store.recentlyStoppedTimer = nil }
            }
            refresh()
        }
    }
}
