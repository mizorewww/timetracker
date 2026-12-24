import Foundation

enum SymbolCatalog {
    nonisolated static let symbolNames = propertyList("SFSymbolOrder", as: [String].self) ?? []

    nonisolated static let symbolNameSet = Set(symbolNames)

    nonisolated static let searchKeywords = propertyList("SFSymbolSearch", as: [String: [String]].self) ?? [:]

    private nonisolated static func propertyList<Value: Decodable>(_ name: String, as type: Value.Type) -> Value? {
        Bundle.main.url(forResource: name, withExtension: "plist")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? PropertyListDecoder().decode(type, from: $0) }
    }

    nonisolated static let curatedSymbols = [
        "checkmark.circle", "folder", "briefcase", "book", "macwindow",
        "square.grid.2x2", "chevron.left.forwardslash.chevron.right",
        "person.2", "pencil.and.list.clipboard", "target", "calendar",
        "clock", "timer", "paintbrush", "chart.bar", "text.document",
        "hammer", "lightbulb", "paperplane", "apple.terminal", "keyboard",
        "graduationcap", "heart", "house", "cart", "creditcard",
        "briefcase.fill", "star", "tag", "tray", "archivebox", "trash",
        "play.fill", "stop.fill", "plus", "magnifyingglass",
    ]
}
