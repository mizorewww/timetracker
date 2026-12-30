import Foundation

nonisolated extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
