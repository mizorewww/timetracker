import SnapKit
import UIKit

/// Self-sizing text of a page: a line of the document, or the title or notes above it.
/// A line owns its `isUserInteractionEnabled` lifecycle: enabled right before becoming
/// first responder and disabled after resigning, so cell reconfiguration never disturbs
/// editing or first responder state.
final class PageTextView: UITextView, UITextViewDelegate {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// False for a line, whose row takes the taps and drags until it has the caret.
    private let isInteractiveWhenIdle: Bool
    /// Keeps a pasted text in one paragraph.
    var isSingleParagraph = false

    var onBeginEditing: (() -> Void)?
    var onChange: ((String) -> Void)?
    /// Characters are being composed (pinyin, for one) and are not part of the text yet.
    var onCompose: ((String) -> Void)?
    var onReturn: ((NSRange) -> Void)?
    var onPasteLines: (([String], NSRange) -> Void)?
    var onBackspaceAtStart: (() -> Void)?
    var onEndEditing: (() -> Void)?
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
    private var appliedStyle: (font: UIFont, color: UIColor, struck: Bool, detectsLinks: Bool, showingLinks: Bool)?

    /// Route Cmd+Z and shake to the window's shared undo manager instead of UITextView's private one.
    override var undoManager: UndoManager? { next?.undoManager }
    /// A line has `isUserInteractionEnabled` false while idle so taps and drags pass
    /// through; keep `canBecomeFirstResponder` true so UIKit can restore focus
    /// after an alert dismisses.
    override var canBecomeFirstResponder: Bool { isEditable && !isHidden && window != nil }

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
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        isUserInteractionEnabled = isInteractiveWhenIdle
        isScrollEnabled = false
        scrollsToTop = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = true
        smartDashesType = .no
        smartQuotesType = .no
        delegate = self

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
        isUserInteractionEnabled = true
        let became = super.becomeFirstResponder()
        if !became { isUserInteractionEnabled = isInteractiveWhenIdle }
        return became
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isUserInteractionEnabled = isInteractiveWhenIdle }
        return resigned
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

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .strikethroughStyle: struckThrough ? NSUnderlineStyle.single.rawValue : 0,
        ]
        let previous = selectedRange
        appliedStyle = (font, color, struckThrough, detectsLinks, showingLinks)

        let attributed = NSMutableAttributedString(string: value, attributes: baseAttributes)
        if showingLinks, let detector = Self.linkDetector, !value.isEmpty {
            let fullRange = NSRange(location: 0, length: attributed.length)
            for match in detector.matches(in: value, options: [], range: fullRange) {
                guard let url = match.url else { continue }
                attributed.addAttributes([
                    .link: url,
                    .foregroundColor: UIColor.tintColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ], range: match.range)
            }
        }
        attributedText = attributed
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

    /// Returns the detected URL under `point` when idle (not editing).
    func url(at point: CGPoint) -> URL? {
        guard appliedStyle?.showingLinks == true,
              !isFirstResponder,
              bounds.contains(point),
              attributedText.length > 0,
              let charRange = characterRange(at: point)
        else { return nil }
        let rect = firstRect(for: charRange)
        guard !rect.isNull, !rect.isInfinite, rect.insetBy(dx: -4, dy: -4).contains(point) else {
            return nil
        }
        let offset = offset(from: beginningOfDocument, to: charRange.start)
        guard offset >= 0, offset < attributedText.length else { return nil }
        return attributedText.attribute(.link, at: offset, effectiveRange: nil) as? URL
    }

    /// Detected links for VoiceOver custom actions when idle.
    func detectedLinks() -> [(title: String, url: URL)] {
        guard appliedStyle?.showingLinks == true, attributedText.length > 0 else { return [] }
        var links: [(String, URL)] = []
        let ns = attributedText.string as NSString
        attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: attributedText.length)) { value, range, _ in
            if let url = value as? URL {
                links.append((ns.substring(with: range), url))
            }
        }
        return links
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
        if isSingleParagraph, replacement.contains(where: \.isNewline),
           let start = position(from: beginningOfDocument, offset: range.location),
           let end = position(from: start, offset: range.length),
           let target = textRange(from: start, to: end)
        {
            replace(target, withText: UserText.singleLine(replacement))
            return false
        }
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

    func textViewDidChange(_: UITextView) {
        // What was typed is newer than what waits to be written.
        if markedTextRange == nil { pending?.text = text ?? "" }
        updatePlaceholderVisibility()
        invalidateCellSize()
        revealCaret()
        guard markedTextRange == nil else { onCompose?(text ?? ""); return }
        onChange?(text ?? "")
    }

    func textViewDidEndEditing(_: UITextView) {
        isUserInteractionEnabled = isInteractiveWhenIdle
        refreshLinkStyling()
        onEndEditing?()
    }
}
