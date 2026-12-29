import Foundation

struct PageLineStore {
    private(set) var lines: [PageLine] = []
    private(set) var linesByDayKey: [String: [PageLine]] = [:]
    private(set) var linesByProjectID: [UUID: [PageLine]] = [:]

    mutating func refresh(lines: [PageLine]) {
        let sorted = lines.sorted { lhs, rhs in
            (lhs.dayKey, lhs.sortOrder, lhs.createdAt, lhs.id)
                < (rhs.dayKey, rhs.sortOrder, rhs.createdAt, rhs.id)
        }
        self.lines = sorted
        linesByDayKey = Dictionary(grouping: sorted.filter { $0.projectID == nil }, by: \.dayKey)
        linesByProjectID = Dictionary(grouping: sorted.filter { $0.projectID != nil }) { $0.projectID! }
            .mapValues {
                $0.sorted { lhs, rhs in
                    (lhs.sortOrder, lhs.createdAt, lhs.id) < (rhs.sortOrder, rhs.createdAt, rhs.id)
                }
            }
    }

    func lines(forDayKey dayKey: String) -> [PageLine] {
        linesByDayKey[dayKey] ?? []
    }

    func lines(forProjectID projectID: UUID) -> [PageLine] {
        linesByProjectID[projectID] ?? []
    }
}
