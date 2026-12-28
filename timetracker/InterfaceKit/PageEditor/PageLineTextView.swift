import SnapKit
import UIKit

/// Single-line/auto-growing text view tailored for a document line editor:
/// - Never creates a new line while an input method (e.g. Chinese Pinyin) has
///   uncommitted `markedTextRange`.
/// - Intercepts plain Return to split/create a sibling line, multi-line paste
///   to create multiple lines, and Backspace at offset 0 to merge upward.
final class PageLineTextView: UITextView, UITextViewDelegate {
    private var echo = TypingEcho()
    private let placeholderLabel = UILabel()
    private var lastFittedHeight: CGFloat = 0

    var onBeginEditing: (() -> Void)?
    var onEndEditing: (() -> Void)?
    var onTextChange: ((String) -> Void)?
    var onReturn: ((NSRange) -> Void)?
    var onPasteMultiLine: ((NSRange, [String]) -> Void)?
    /// Returns true if the backspace at offset 0 was handled structurally.
    var onBackspaceAtStart: (() -> Bool)?

    var placeholderText: String? {
        didSet {
            placeholderLabel.text = placeholderText
            updatePlaceholderVisibility()
        }
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        backgroundColor = .clear
        scrollsToTop = false
        isScrollEnabled = false
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        smartDashesType = .no
        smartQuotesType = .no
        returnKeyType = .default
        delegate = self

        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.adjustsFontSizeToFitWidth = true
        placeholderLabel.minimumScaleFactor = 0.7
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
        placeholderLabel.snp.makeConstraints { make in
            make.top.equalToSuperview()
            make.horizontalEdges.equalToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var font: UIFont? {
        didSet {
            placeholderLabel.font = font
        }
    }

    func applyStyle(
        text: String,
        font: UIFont,
        textColor: UIColor,
        isStruckThrough: Bool,
        forceReplace: Bool
    ) {
        self.font = font
        placeholderLabel.font = font

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .strikethroughStyle: isStruckThrough ? NSUnderlineStyle.single.rawValue : 0,
        ]
        typingAttributes = attributes

        guard markedTextRange == nil else {
            updatePlaceholderVisibility()
            return
        }

        let shouldUpdateText = forceReplace || (echo.isNew(text) && self.text != text)
        if shouldUpdateText {
            let previousSelection = isFirstResponder ? selectedRange : nil
            if forceReplace { echo = TypingEcho() }
            attributedText = NSAttributedString(string: text, attributes: attributes)
            if let previousSelection {
                let length = (text as NSString).length
                let clampedLocation = min(previousSelection.location, length)
                let clampedLength = min(previousSelection.length, max(0, length - clampedLocation))
                selectedRange = NSRange(location: clampedLocation, length: clampedLength)
            }
        } else {
            // Keep existing text & caret intact; only refresh visual attributes
            // (e.g. font/color/strikethrough change on kind or completion toggle).
            let fullRange = NSRange(location: 0, length: (self.text as NSString).length)
            if fullRange.length > 0 {
                let savedSelection = selectedRange
                textStorage.beginEditing()
                textStorage.setAttributes(attributes, range: fullRange)
                textStorage.endEditing()
                if isFirstResponder { selectedRange = savedSelection }
            }
        }
        updatePlaceholderVisibility()
    }

    func setCaretOffset(_ utf16Offset: Int) {
        let clamped = max(0, min(utf16Offset, (text as NSString).length))
        selectedRange = NSRange(location: clamped, length: 0)
    }

    func resetEcho() {
        echo = TypingEcho()
    }

    override func deleteBackward() {
        if markedTextRange == nil,
           let selected = selectedTextRange,
           selected.isEmpty,
           offset(from: beginningOfDocument, to: selected.start) == 0,
           onBackspaceAtStart?() == true
        {
            return
        }
        super.deleteBackward()
    }

    func textViewDidBeginEditing(_: UITextView) {
        lastFittedHeight = bounds.height
        onBeginEditing?()
        revealCaret()
    }

    func textViewDidEndEditing(_: UITextView) {
        onEndEditing?()
    }

    func textView(
        _: UITextView,
        shouldChangeTextIn range: NSRange,
        replacementText replacement: String
    ) -> Bool {
        // Never intercept Return or newlines while an IME (such as Chinese
        // Pinyin) is composing candidates.
        guard markedTextRange == nil else { return true }

        if replacement == "\n" {
            onReturn?(range)
            return false
        }

        if replacement.contains(where: \.isNewline) {
            let normalized = replacement
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let parts = normalized.components(separatedBy: "\n")
            if parts.count > 1 {
                onPasteMultiLine?(range, parts)
                return false
            }
        }
        return true
    }

    func textViewDidChange(_: UITextView) {
        updatePlaceholderVisibility()
        if markedTextRange == nil {
            echo.typed(text)
            onTextChange?(text)
        }
        let width = bounds.width > 0 ? bounds.width : 200
        let fitted = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        if abs(fitted - lastFittedHeight) > 0.5 {
            lastFittedHeight = fitted
            invalidateCellSize()
        }
        revealCaret()
    }

    private func updatePlaceholderVisibility() {
        let isEmpty = text.isEmpty && markedTextRange == nil
        placeholderLabel.hide(when: isEmpty == false || placeholderText == nil)
    }
}
