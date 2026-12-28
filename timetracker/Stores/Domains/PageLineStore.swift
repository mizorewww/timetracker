import Foundation

struct PageLineStore {
    private(set) var lines: [PageLine] = []
    private(set) var linesByDayKey: [String: [PageLine]] = [:]

    mutating func refresh(lines: [PageLine]) {
        let sorted = lines.sorted { lhs, rhs in
            (lhs.dayKey, lhs.sortOrder, lhs.createdAt, lhs.id)
                < (rhs.dayKey, rhs.sortOrder, rhs.createdAt, rhs.id)
        }
        self.lines = sorted
        linesByDayKey = Dictionary(grouping: sorted, by: \.dayKey)
    }

    func lines(forDayKey dayKey: String) -> [PageLine] {
        linesByDayKey[dayKey] ?? []
    }
}
