import SnapKit
import UIKit

/// Single-row `UITextView` that owns its own `isUserInteractionEnabled` lifecycle:
/// enabled right before becoming first responder and disabled after resigning,
/// so cell reconfiguration never disturbs editing or first responder state.
final class PageTextView: UITextView, UITextViewDelegate {
    weak var pageUndoManager: UndoManager?

    var onBeginEditing: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onReturn: ((NSRange) -> Void)?
    var onPasteLines: (([String], NSRange) -> Void)?
    var onBackspaceAtStart: (() -> Void)?
    var onEndEditing: (() -> Void)?

    var placeholder: String? {
        didSet { placeholderLabel.text = placeholder; updatePlaceholderVisibility() }
    }

    private let placeholderLabel = UILabel()
    private var appliedStyle: (font: UIFont, color: UIColor, struck: Bool)?

    override var undoManager: UndoManager? { pageUndoManager ?? super.undoManager }
    /// `isUserInteractionEnabled` stays false while idle so taps and drags pass
    /// through; keep `canBecomeFirstResponder` true so UIKit can restore focus
    /// after an alert dismisses.
    override var canBecomeFirstResponder: Bool { isEditable && !isHidden && window != nil }

    init() {
        super.init(frame: .zero, textContainer: nil)
        backgroundColor = .clear
        isUserInteractionEnabled = false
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
        placeholderLabel.snp.makeConstraints { $0.top.horizontalEdges.equalToSuperview() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        isUserInteractionEnabled = true
        let became = super.becomeFirstResponder()
        if !became { isUserInteractionEnabled = false }
        return became
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isUserInteractionEnabled = false }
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

    func apply(text value: String, font: UIFont, color: UIColor, struckThrough: Bool) {
        placeholderLabel.font = font
        guard markedTextRange == nil else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .strikethroughStyle: struckThrough ? NSUnderlineStyle.single.rawValue : 0,
        ]
        let textChanged = text != value
        let styleSame = appliedStyle?.font == font && appliedStyle?.color == color && appliedStyle?.struck == struckThrough
        guard textChanged || !styleSame else { updatePlaceholderVisibility(); return }

        let previous = selectedRange
        appliedStyle = (font, color, struckThrough)
        attributedText = NSAttributedString(string: value, attributes: attributes)
        // Setting an empty text leaves the attributes of the row shown before.
        typingAttributes = attributes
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
        selectedRange = NSRange(location: min(max(0, utf16Offset), (text as NSString).length), length: 0)
    }

    func placeCaret(at point: CGPoint) {
        // Above or below the text the nearest place would be its start or end.
        let first = caretRect(for: beginningOfDocument).midY, last = caretRect(for: endOfDocument).midY
        let clamped = CGPoint(x: point.x, y: min(max(point.y, first), max(first, last)))
        if let pos = closestPosition(to: clamped) {
            selectedTextRange = textRange(from: pos, to: pos)
        } else {
            setCaret(utf16Offset: (text as NSString).length)
        }
    }

    private func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty || markedTextRange != nil || placeholder == nil
    }

    func textViewDidBeginEditing(_: UITextView) { onBeginEditing?() }

    func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard markedTextRange == nil else { return true }
        if replacement == "\n" { onReturn?(range); return false }
        if replacement.contains(where: \.isNewline) {
            let parts = replacement
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            if parts.count >= 2 { onPasteLines?(parts, range); return false }
        }
        return true
    }

    func textViewDidChange(_: UITextView) {
        updatePlaceholderVisibility()
        invalidateCellSize()
        revealCaret()
        guard markedTextRange == nil else { return }
        onChange?(text ?? "")
    }

    func textViewDidEndEditing(_: UITextView) {
        isUserInteractionEnabled = false
        onEndEditing?()
    }
}
