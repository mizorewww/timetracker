import SnapKit
import UIKit

/// Self-sizing text of a page: a line of the document, or the title or notes above it.
/// A line takes touches only from right before it becomes first responder until it resigns, so
/// cell reconfiguration never disturbs editing or first responder state.
final class PageTextView: GrowingTextView {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// False for a line, whose row takes the taps and drags until it has the caret.
    private let isInteractiveWhenIdle: Bool

    var onBeginEditing: (() -> Void)?
    /// Characters are being composed (pinyin, for one) and are not part of the text yet.
    var onCompose: ((String) -> Void)?
    var onReturn: ((NSRange) -> Void)?
    var onPasteLines: (([String], NSRange) -> Void)?
    var onBackspaceAtStart: (() -> Void)?
    var onIndent: (() -> Void)?
    var onOutdent: (() -> Void)?

    var placeholder: String? {
        didSet { placeholderLabel.text = placeholder; updatePlaceholderVisibility() }
    }

    private let placeholderLabel = UILabel()
    private var placeholderTop: Constraint?

    override var textContainerInset: UIEdgeInsets {
        didSet { placeholderTop?.update(offset: textContainerInset.top) }
    }

    /// What the list wants in the line that has the caret, until `writePending()`.
    private var pending: (text: String, font: UIFont, color: UIColor, struck: Bool, detectsLinks: Bool)?
    private var hasLinks = false
    private var appliedStyle: (font: UIFont, color: UIColor, struck: Bool, detectsLinks: Bool, showingLinks: Bool)?

    /// Typing in a line is a step of the page and so of the window. The title and the
    /// notes keep what was typed, as every other field does.
    override var undoManager: UndoManager? { isInteractiveWhenIdle ? super.undoManager : next?.undoManager }

    /// Also while idle, so that UIKit can restore the focus after an alert.
    override var canBecomeFirstResponder: Bool { !isHidden && window != nil }

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return super.keyCommands }
        var commands = super.keyCommands ?? []
        if onIndent != nil {
            let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleIndentKey))
            tab.wantsPriorityOverSystemBehavior = true
            commands.append(tab)
        }
        if onOutdent != nil {
            let shiftTab = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleOutdentKey))
            shiftTab.wantsPriorityOverSystemBehavior = true
            commands.append(shiftTab)
        }
        return commands
    }

    init(isInteractiveWhenIdle: Bool = false) {
        self.isInteractiveWhenIdle = isInteractiveWhenIdle
        super.init()
        isUserInteractionEnabled = isInteractiveWhenIdle

        placeholderLabel.textColor = .tertiaryLabel
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.adjustsFontForContentSizeCategory = true
        addSubview(placeholderLabel)
        placeholderLabel.snp.makeConstraints { make in
            placeholderTop = make.top.equalToSuperview().constraint
            make.horizontalEdges.equalToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        isEditable = true
        isUserInteractionEnabled = true
        let became = super.becomeFirstResponder()
        if !became { updateIdleInteraction() }
        return became
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { updateIdleInteraction() }
        return resigned
    }

    /// An idle line leaves everything to its row, except for its links, which are the text
    /// view's own. Those only work in a text that cannot be edited.
    private func updateIdleInteraction() {
        isEditable = hasLinks == false
        isUserInteractionEnabled = isInteractiveWhenIdle || hasLinks
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard isFirstResponder == false, hasLinks else { return super.point(inside: point, with: event) }
        var isOnLink = false
        attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: attributedText.length)) { link, range, stop in
            guard link != nil,
                  let start = position(from: beginningOfDocument, offset: range.location),
                  let end = position(from: start, offset: range.length),
                  let place = textRange(from: start, to: end)
            else { return }
            isOnLink = selectionRects(for: place).contains { $0.rect.contains(point) }
            stop.pointee = ObjCBool(isOnLink)
        }
        return isOnLink
    }

    override func accessibilityActivate() -> Bool {
        becomeFirstResponder()
    }

    override func deleteBackward() {
        if markedTextRange == nil, selectedRange.location == 0, selectedRange.length == 0 {
            onBackspaceAtStart?()
            return
        }
        super.deleteBackward()
    }

    @objc private func handleIndentKey() {
        guard markedTextRange == nil else { return }
        onIndent?()
    }

    @objc private func handleOutdentKey() {
        guard markedTextRange == nil else { return }
        onOutdent?()
    }

    /// Setting text delivers key presses that are still queued. A Return among them would
    /// edit the list in the middle of its refresh, so the line with the caret waits.
    func apply(text value: String, font: UIFont, color: UIColor, struckThrough: Bool, detectsLinks: Bool = false) {
        pending = (value, font, color, struckThrough, detectsLinks)
        if isFirstResponder == false { writePending() }
    }

    /// Call this outside a refresh of the list.
    func writePending() {
        guard pending != nil, markedTextRange == nil else { return }
        if isFirstResponder {
            // Queued key presses go in first. They change what is to be written.
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
        }
        guard let latest = pending, markedTextRange == nil else { return }
        pending = nil
        write(
            text: latest.text, font: latest.font, color: latest.color,
            struckThrough: latest.struck, detectsLinks: latest.detectsLinks
        )
    }

    private func write(text value: String, font: UIFont, color: UIColor, struckThrough: Bool, detectsLinks: Bool) {
        placeholderLabel.font = font
        updatePlaceholderVisibility()
        guard markedTextRange == nil else { return }

        let showingLinks = detectsLinks && !isFirstResponder
        let textChanged = text != value
        let styleSame = appliedStyle?.font == font
            && appliedStyle?.color == color
            && appliedStyle?.struck == struckThrough
            && appliedStyle?.detectsLinks == detectsLinks
            && appliedStyle?.showingLinks == showingLinks
        guard textChanged || !styleSame else { updatePlaceholderVisibility(); return }

        let baseAttributes = NSAttributedString.strikethroughAttributes(
            completed: struckThrough,
            font: font,
            color: color
        )
        let previous = selectedRange
        appliedStyle = (font, color, struckThrough, detectsLinks, showingLinks)

        let attributed = NSMutableAttributedString(string: value, attributes: baseAttributes)
        hasLinks = false
        if showingLinks, let detector = Self.linkDetector, !value.isEmpty {
            let fullRange = NSRange(location: 0, length: attributed.length)
            for match in detector.matches(in: value, options: [], range: fullRange) {
                guard let url = match.url else { continue }
                attributed.addAttributes([.link: url, .underlineStyle: NSUnderlineStyle.single.rawValue], range: match.range)
                hasLinks = true
            }
        }
        attributedText = attributed
        if isFirstResponder == false { updateIdleInteraction() }
        // Setting an empty text leaves the attributes of the row shown before.
        typingAttributes = baseAttributes
        let maxOffset = (value as NSString).length
        if isFirstResponder {
            let loc = min(previous.location, maxOffset)
            selectedRange = NSRange(location: loc, length: min(previous.length, maxOffset - loc))
        } else if textChanged {
            selectedRange = NSRange(location: maxOffset, length: 0)
        }
        updatePlaceholderVisibility()
    }

    func setCaret(utf16Offset: Int) {
        guard markedTextRange == nil else { return }
        selectedRange = NSRange(location: min(max(0, utf16Offset), (text as NSString).length), length: 0)
    }

    func placeCaret(at point: CGPoint) {
        guard markedTextRange == nil else { return }
        // Above or below the text the nearest place would be its start or end.
        let first = caretRect(for: beginningOfDocument).midY, last = caretRect(for: endOfDocument).midY
        let clamped = CGPoint(x: point.x, y: min(max(point.y, first), max(first, last)))
        if let pos = closestPosition(to: clamped) {
            selectedTextRange = textRange(from: pos, to: pos)
        } else {
            setCaret(utf16Offset: (text as NSString).length)
        }
    }

    /// Drops characters still being composed, with the caret back where they began.
    func discardComposition(keeping value: String) {
        guard let start = markedTextRange?.start else { return }
        let caret = offset(from: beginningOfDocument, to: start)
        // Text set during a composition leaves the composed characters in place.
        unmarkText()
        text = value
        pending?.text = value
        setCaret(utf16Offset: caret)
        updatePlaceholderVisibility()
    }

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty || markedTextRange != nil || placeholder == nil
    }

    private func refreshLinkStyling() {
        writePending()
        guard let style = appliedStyle, style.detectsLinks else { return }
        write(
            text: text ?? "",
            font: style.font,
            color: style.color,
            struckThrough: style.struck,
            detectsLinks: style.detectsLinks
        )
    }

    func textViewDidBeginEditing(_: UITextView) {
        refreshLinkStyling()
        onBeginEditing?()
    }

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard markedTextRange == nil else { return true }
        if replacement == "\t", let onIndent { onIndent(); return false }
        if replacement == "\n", let onReturn { onReturn(range); return false }
        if isSingleParagraph, replacement.contains(where: \.isNewline) { insertOnOneLine(replacement, in: range); return false }
        if let onPasteLines, replacement.contains(where: \.isNewline) {
            let parts = replacement
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            if parts.count >= 2 { onPasteLines(parts, range); return false }
        }
        return true
    }

    override func textViewDidChange(_ view: UITextView) {
        // What was typed is newer than what waits to be written.
        if markedTextRange == nil { pending?.text = text ?? "" }
        updatePlaceholderVisibility()
        super.textViewDidChange(view)
        guard markedTextRange == nil else { onCompose?(text ?? ""); return }
        onChange?(text ?? "")
    }

    override func textViewDidEndEditing(_ view: UITextView) {
        updateIdleInteraction()
        refreshLinkStyling()
        super.textViewDidEndEditing(view)
    }
}
