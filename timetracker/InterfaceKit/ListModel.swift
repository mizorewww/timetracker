import UIKit

/// One action offered by a row. The same value feeds context menus, swipe
/// actions and VoiceOver, so they cannot drift apart.
struct RowAction {
    let title: String
    var symbol: String?
    var isDestructive = false
    var isEnabled = true
    var tint: UIColor?
    var identifier: String?
    let handler: () -> Void

    var menuElement: UIAction {
        var attributes: UIMenuElement.Attributes = []
        if isDestructive { attributes.insert(.destructive) }
        if isEnabled == false { attributes.insert(.disabled) }
        let action = UIAction(
            title: title,
            image: symbol.flatMap { UIImage(systemName: $0) },
            attributes: attributes
        ) { _ in handler() }
        action.accessibilityIdentifier = identifier
        return action
    }

    /// Destructive actions go in their own final section.
    static func menu(_ actions: [RowAction]) -> UIMenu? {
        guard actions.isEmpty == false else { return nil }
        let groups = [actions.filter { !$0.isDestructive }, actions.filter(\.isDestructive)]
        return UIMenu(children: groups.filter { !$0.isEmpty }.map { group in
            UIMenu(options: .displayInline, children: group.map(\.menuElement))
        })
    }
}

/// One row of a `ListViewController`.
struct ListRow {
    /// Unique across the whole list.
    let id: String
    /// Everything the row shows. While it stays equal the visible cell is left
    /// alone; nil refreshes the cell on every update.
    var content: AnyHashable?
    var configuration: (UICellConfigurationState) -> any UIContentConfiguration
    var accessories: [UICellAccessory] = []
    var identifier: String?
    var indentationLevel = 0
    /// Selected rows are highlighted, as in a sidebar.
    var isSelected = false
    /// Dims the row and takes it out of reach while its content belongs to
    /// something no longer selected. The next content replaces it in place.
    var isStale = false
    var background: ((UICellConfigurationState) -> UIBackgroundConfiguration)?
    var onSelect: (() -> Void)?
    var leadingSwipe: [RowAction] = []
    var trailingSwipe: [RowAction] = []
    var menu: [RowAction] = []
}

struct ListSection {
    let id: String
    var header: String?
    /// Replaces the plain text header.
    var headerConfiguration: (any UIContentConfiguration)?
    var footer: String?
    var rows: [ListRow]
    /// Makes the section's rows draggable; receives every row ID in its new
    /// order.
    var onReorder: (([String]) -> Void)?
}
