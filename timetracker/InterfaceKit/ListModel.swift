import UIKit

/// One action offered by a row. The same value feeds context menus, swipe
/// actions and VoiceOver, so they cannot drift apart.
struct RowAction {
    enum Group {
        case timer
        case standard
        case leaveDay
    }

    let title: String
    /// A shorter title where space is tight, such as on a swipe button.
    var swipeTitle: String?
    var symbol: String?
    var group: Group = .standard
    var isDestructive = false
    var isEnabled = true
    /// Said in the menu while the action is off.
    var disabledReason: String?
    /// Destructive actions never run on a full swipe.
    var allowsFullSwipe = true
    var tint: UIColor?
    var handler: () -> Void

    var menuElement: UIAction {
        var attributes: UIMenuElement.Attributes = []
        if isDestructive { attributes.insert(.destructive) }
        if isEnabled == false { attributes.insert(.disabled) }
        return UIAction(
            title: title,
            subtitle: isEnabled ? nil : disabledReason,
            image: symbol.flatMap { UIImage(systemName: $0) },
            attributes: attributes
        ) { _ in handler() }
    }

    /// Timer actions get their own leading inline section so mis-taps never hit
    /// completion or management actions; destructive actions go in their own final section.
    static func menu(_ actions: [RowAction], title: String? = nil) -> UIMenu? {
        guard actions.isEmpty == false else { return nil }
        let groups = [
            actions.filter { !$0.isDestructive && $0.group == .timer },
            actions.filter { !$0.isDestructive && $0.group != .timer },
            actions.filter(\.isDestructive),
        ]
        return UIMenu(title: title ?? "", children: groups.filter { !$0.isEmpty }.map { group in
            UIMenu(options: .displayInline, children: group.map(\.menuElement))
        })
    }
}

/// One row of a `ListViewController`.
struct ListRow {
    /// Unique across the whole list.
    var id: String
    /// Everything the row shows. While it stays equal the visible cell is left
    /// alone; nil refreshes the cell on every update.
    var content: AnyHashable?
    var configuration: (UICellConfigurationState) -> any UIContentConfiguration
    var accessories: [UICellAccessory] = []
    /// Drawn before the content.
    var icon: (symbol: String, tint: UIColor)?
    /// For UI tests.
    var identifier: String?
    var accessibilityHint: String?
    var accessibilityCustomActions: [UIAccessibilityCustomAction] = []
    /// For a row that shows or hides the rows below it; draws a chevron.
    var isExpanded: Bool?
    var indentationLevel = 0
    /// Selected rows are highlighted, as in a sidebar.
    var isSelected = false
    /// Whether arriving by arrow key runs the row's action in a sidebar.
    var actsOnFocus = true
    /// Whether the row can be dragged in a section with `onReorder`.
    var isReorderable = true
    /// For a row that can also be dropped into another view.
    var dragItem: (() -> UIDragItem?)?
    /// Whether the row can be chosen in system editing / multi-select mode.
    var isSelectableInEditingMode = false
    /// VoiceOver label spoken for the whole row while multi-selecting.
    var editingAccessibilityLabel: String?
    /// Dims the row and takes it out of reach while its content belongs to
    /// something no longer selected. The next content replaces it in place.
    var isStale = false
    var background: ((UICellConfigurationState) -> UIBackgroundConfiguration)?
    var onSelect: (() -> Void)?
    var leadingSwipe: [RowAction] = []
    var trailingSwipe: [RowAction] = []
    var menu: [RowAction] = []
    /// Offers `menu` from an ellipsis as well, headed by this title.
    var menuButtonTitle: String?
    /// Stands above the actions, where one row looks much like the next.
    var menuTitle: String?
    /// A pointer cannot swipe, so a row without a menu offers its swipe actions.
    var contextMenu: [RowAction] { menu.isEmpty ? leadingSwipe + trailingSwipe : menu }

    func icon(_ symbol: String, _ tint: UIColor) -> ListRow {
        var row = self
        row.icon = (symbol, tint)
        row.content = content.map { [$0, symbol, tint] as [AnyHashable] }
        return row
    }

    /// Offers `text` for copying from the row's menu.
    func copyable(_ text: String) -> ListRow {
        var row = self
        row.menu.append(RowAction(title: AppStrings.localized("common.copy"), symbol: "doc.on.doc") {
            UIPasteboard.general.string = text
        })
        return row
    }

    func icon(_ visual: TaskVisualPresentation) -> ListRow {
        icon(visual.symbolName, UIColor.taskOrBlue(hex: visual.colorHex))
    }
}

struct ListSection {
    var id: String
    var header: String?
    /// Replaces the plain text header.
    var headerConfiguration: (any UIContentConfiguration)?
    var footer: String?
    var rows: [ListRow]
    /// Overrides the list's own appearance for this section.
    var appearance: UICollectionLayoutListConfiguration.Appearance?
    /// Overrides the room above and below the section inside an insetGrouped list.
    var verticalInsets: (top: CGFloat?, bottom: CGFloat?)?
    /// Overrides the default cell background color for rows without a custom `background`.
    var backgroundColor: UIColor?
    /// Gives every row a card of its own. A tap in the gap between two does nothing,
    /// where it would have started the wrong timer.
    var separatesRows = false
    /// Makes the section's rows draggable; receives every row ID in its new
    /// order.
    var onReorder: (([String]) -> Void)?
    /// Rows can also be dragged to the section with this ID, and between sections with the same group. The one they
    /// go to receives its new rows.
    var reorderGroup: String?

    var cards: [ListSection] {
        guard separatesRows, rows.count > 1 else { return [self] }
        return rows.enumerated().map { index, row in
            let isFirst = index == 0, isLast = index == rows.count - 1
            var card = self
            card.rows = [row]
            card.verticalInsets = (isFirst ? nil : 6, isLast ? nil : 6)
            if isFirst == false {
                card.id = "\(id).\(row.id)"
                card.header = nil
                card.headerConfiguration = nil
            }
            if isLast == false { card.footer = nil }
            return card
        }
    }
}
