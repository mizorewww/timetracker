import MarkdownView
import UIKit

extension ListRow {
    /// Rendered, selectable Markdown.
    static func markdown(id: String, text: String, identifier: String? = nil) -> ListRow {
        ListRow(
            id: id,
            content: text,
            configuration: { _ in
                ViewConfiguration<MarkdownRowView> { $0.setMarkdown(text) }
            },
            identifier: identifier
        )
    }
}

/// The Markdown view only knows its height for a given width, so the height
/// follows each layout.
private final class MarkdownRowView: UIView {
    private let textView = MarkdownTextView()
    private lazy var height = heightAnchor.constraint(equalToConstant: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        textView.pin(to: self)
        height.priority = .defaultHigh
        height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setMarkdown(_ text: String) {
        textView.setMarkdown(text)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let fitting = ceil(textView.boundingSize(for: bounds.width).height)
        guard bounds.width > 0, height.constant != fitting else { return }
        height.constant = fitting
        invalidateCellSize()
    }
}
