import UIKit

/// A text view that grows with its content.
class GrowingTextView: UITextView, UITextViewDelegate {
    var onChange: ((String) -> Void)?
    var onEndEditing: (() -> Void)?
    /// Keeps a pasted text in one paragraph.
    var isSingleParagraph = false

    init() {
        super.init(frame: .zero, textContainer: nil)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        backgroundColor = .clear
        // A tap on the status bar works while only the page itself takes it.
        scrollsToTop = false
        isScrollEnabled = false
        // One flashed while the view changed its width.
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        // Markdown stays as typed: "---" is a line, not a dash.
        smartDashesType = .no
        smartQuotesType = .no
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func insertOnOneLine(_ pasted: String, in range: NSRange) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let target = textRange(from: start, to: end)
        else { return }
        replace(target, withText: UserText.singleLine(pasted))
    }

    func textViewDidChange(_: UITextView) {
        invalidateCellSize()
        revealCaret()
    }

    func textViewDidEndEditing(_: UITextView) {
        onEndEditing?()
        // What was typed is one step of the window from here on.
        if undoManager !== next?.undoManager { undoManager?.removeAllActions() }
    }
}
