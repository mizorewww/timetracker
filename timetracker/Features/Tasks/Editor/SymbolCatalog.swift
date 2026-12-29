import Foundation

struct SymbolCategory: Decodable, Hashable, Sendable {
    let key: String
    let icon: String
    let symbols: [String]

    var localizedTitle: String {
        AppStrings.localized("editor.symbol.category.\(key)")
    }
}

enum SymbolCatalog {
    nonisolated static let symbolNames = propertyList("SFSymbolOrder", as: [String].self) ?? []

    nonisolated static let symbolNameSet = Set(symbolNames)

    nonisolated static let searchKeywords = propertyList("SFSymbolSearch", as: [String: [String]].self) ?? [:]

    nonisolated static let categories = propertyList("SFSymbolCategories", as: [SymbolCategory].self) ?? []

    private nonisolated static func propertyList<Value: Decodable>(_ name: String, as type: Value.Type) -> Value? {
        Bundle.main.url(forResource: name, withExtension: "plist")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? PropertyListDecoder().decode(type, from: $0) }
    }
}
