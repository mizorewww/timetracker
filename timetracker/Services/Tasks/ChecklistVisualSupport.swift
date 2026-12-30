import Foundation

enum ChecklistVisualSanitizer {
    nonisolated static let defaultIcon = "checkmark.circle"
    nonisolated static let defaultColor = "1677FF"

    nonisolated static func sanitizedIcon(_ iconName: String?, fallback: String = defaultIcon) -> String {
        let trimmed = iconName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty,
              SymbolCatalog.symbolNameSet.contains(trimmed)
        else {
            return fallback
        }
        return trimmed
    }

    nonisolated static func sanitizedColor(_ colorHex: String?, fallback: String? = nil) -> String {
        [colorHex, fallback, defaultColor]
            .lazy
            .compactMap(TaskColorPalette.normalizedHex)
            .first ?? defaultColor
    }

    nonisolated static func isDefault(iconName: String?, colorHex: String?) -> Bool {
        sanitizedIcon(iconName) == defaultIcon &&
            sanitizedColor(colorHex) == defaultColor
    }
}
