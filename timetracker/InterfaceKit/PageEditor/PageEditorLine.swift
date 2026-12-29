import Foundation

/// One line of a page as the editor holds it. Knows no day and no project.
struct PageEditorLine: Identifiable, Hashable {
    struct Task: Hashable {
        var title: String
        var isCompleted: Bool
        var colorHex: String?
        var details: [String]
        var reason: String?
        var timerKind: TaskTimerActionKind?
        var runningSince: Date?
        var isNext: Bool
        var runningIdentifier: String?
    }

    let id: UUID
    var kind: PageLineKind
    var text: String
    var sortOrder: Double
    var taskID: UUID?
    /// Parent task within a project page; nil for top-level lines and all day-page lines.
    var parentID: UUID?
    var isStep = false
    var task: Task?

    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isEmptyDraft: Bool { taskID == nil && isBlank }

    func persistedFieldsEqual(_ other: PageEditorLine) -> Bool {
        id == other.id && kind == other.kind && text == other.text
            && sortOrder == other.sortOrder && taskID == other.taskID
            && parentID == other.parentID && isStep == other.isStep
    }
}

extension [PageEditorLine] {
    struct EditResult {
        var lines: [PageEditorLine]
        var focus: (id: UUID, offset: Int)
    }

    // MARK: - Hierarchy Queries

    /// Nesting depth of every line computed from `parentID` links within the array.
    func depths() -> [UUID: Int] {
        guard contains(where: { $0.parentID != nil }) else { return [:] }
        let parentByID = Dictionary(uniqueKeysWithValues: map { ($0.id, $0.parentID) })
        var result: [UUID: Int] = [:]
        for line in self {
            var depth = 0
            var current = line.parentID
            var visited: Set<UUID> = [line.id]
            while let pid = current, parentByID[pid] != nil, visited.insert(pid).inserted {
                depth += 1
                current = parentByID[pid] ?? nil
            }
            result[line.id] = depth
        }
        return result
    }

    func depth(of lineID: UUID) -> Int {
        depths()[lineID] ?? 0
    }

    /// Contiguous range covering `self[index]` and all of its descendants.
    func subtreeRange(at index: Int) -> Range<Int> {
        guard indices.contains(index) else { return index ..< index }
        var descendants: Set<UUID> = [self[index].id]
        var end = index + 1
        while end < count, let pid = self[end].parentID, descendants.contains(pid) {
            descendants.insert(self[end].id)
            end += 1
        }
        return index ..< end
    }

    func canIndent(lineID: UUID) -> Bool {
        guard let index = firstIndex(where: { $0.id == lineID }),
              self[index].kind == .task
        else { return false }
        let parent = self[index].parentID
        guard let prevIndex = (0 ..< index).last(where: { self[$0].parentID == parent }),
              self[prevIndex].kind == .task,
              self[prevIndex].taskID != nil || !self[prevIndex].isBlank
        else { return false }
        return true
    }

    /// Makes `lineID` the last subtask of the immediately preceding sibling task; descendants follow.
    func indenting(lineID: UUID) -> [PageEditorLine]? {
        guard canIndent(lineID: lineID),
              let index = firstIndex(where: { $0.id == lineID }),
              let prevIndex = (0 ..< index).last(where: { self[$0].parentID == self[index].parentID })
        else { return nil }
        var next = self
        next[index].parentID = next[prevIndex].id
        next.assignSortOrder(at: index)
        return next
    }

    func canOutdent(lineID: UUID) -> Bool {
        guard let index = firstIndex(where: { $0.id == lineID }),
              let parentID = self[index].parentID
        else { return false }
        return contains(where: { $0.id == parentID })
    }

    /// Moves `lineID` (with its descendants) right after its parent's remaining subtree.
    func outdenting(lineID: UUID) -> [PageEditorLine]? {
        guard let index = firstIndex(where: { $0.id == lineID }),
              let parentID = self[index].parentID,
              let originalParentIndex = firstIndex(where: { $0.id == parentID })
        else { return nil }
        let grandParentID = self[originalParentIndex].parentID
        let range = subtreeRange(at: index)
        var next = self
        var moved = Array(next[range])
        next.removeSubrange(range)
        guard let parentIndex = next.firstIndex(where: { $0.id == parentID }) else { return nil }
        let insertAt = next.subtreeRange(at: parentIndex).upperBound
        moved[0].parentID = grandParentID
        next.insert(contentsOf: moved, at: insertAt)
        next.assignSortOrder(at: insertAt)
        return next
    }

    // MARK: - Text & Structure Edits

    func splitting(lineID: UUID, replacing utf16Range: NSRange) -> EditResult? {
        guard let index = firstIndex(where: { $0.id == lineID }) else { return nil }
        var next = self
        let line = next[index]

        if line.kind != .text, line.isEmptyDraft {
            if line.parentID != nil, let outdented = outdenting(lineID: line.id) {
                return EditResult(lines: outdented, focus: (line.id, 0))
            }
            next[index].kind = .text
            next[index].text = ""
            next[index].parentID = nil
            return EditResult(lines: next, focus: (line.id, 0))
        }

        let (head, tail, loc, end) = Self.slice(line.text, removing: utf16Range)
        if loc == 0, end == 0, !line.isBlank {
            let insertedKind: PageLineKind = line.parentID != nil ? .task : .text
            let inserted = PageEditorLine(
                id: UUID(), kind: insertedKind, text: "", sortOrder: 0,
                parentID: line.parentID
            )
            next.insert(inserted, at: index)
            next.assignSortOrder(at: index)
            return EditResult(lines: next, focus: (line.id, 0))
        }

        if line.taskID == nil || !head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next[index].text = head
        }
        // Text follows a heading; a list of tasks goes on.
        let created = PageEditorLine(
            id: UUID(), kind: line.kind == .heading ? .text : line.kind, text: tail, sortOrder: 0,
            parentID: line.kind == .task ? line.parentID : nil
        )
        let insertAt = next.subtreeRange(at: index).upperBound
        next.insert(created, at: insertAt)
        next.assignSortOrder(at: insertAt)
        return EditResult(lines: next, focus: (created.id, 0))
    }

    func mergingUp(lineID: UUID) -> EditResult? {
        guard let index = firstIndex(where: { $0.id == lineID }) else { return nil }
        var next = self
        if next[index].isStep, next[index].isBlank, let title = next[index].task?.title {
            next[index].isStep = false
            next[index].text = title
            return EditResult(lines: next, focus: (lineID, (title as NSString).length))
        }
        if next[index].kind == .task, next[index].parentID != nil, let outdented = outdenting(lineID: lineID) {
            return EditResult(lines: outdented, focus: (lineID, 0))
        }
        if next[index].kind != .text {
            next[index].kind = .text
            next[index].taskID = nil
            next[index].parentID = nil
            next[index].isStep = false
            next[index].task = nil
            return EditResult(lines: next, focus: (lineID, 0))
        }
        guard index > 0 else { return nil }
        let prev = next[index - 1]
        let join = (prev.text as NSString).length
        if !next[index].text.isEmpty {
            next[index - 1].text += prev.kind == .task ? UserText.singleLine(next[index].text) : next[index].text
        }
        next.remove(at: index)
        return EditResult(lines: next, focus: (prev.id, join))
    }

    func pasting(parts: [String], into lineID: UUID, replacing utf16Range: NSRange) -> EditResult? {
        guard parts.count >= 2, let index = firstIndex(where: { $0.id == lineID }) else { return nil }
        var next = self
        let line = next[index]
        let (prefix, suffix, _, _) = Self.slice(line.text, removing: utf16Range)
        next[index].text = prefix + parts[0]

        let baseTarget = next.subtreeRange(at: index).upperBound
        let inheritedParent = line.kind == .task ? line.parentID : nil
        var focus = (line.id, 0)
        for (offset, part) in parts.dropFirst().enumerated() {
            let isLast = offset == parts.count - 2
            let created = PageEditorLine(
                id: UUID(), kind: line.kind, text: isLast ? part + suffix : part, sortOrder: 0,
                parentID: inheritedParent
            )
            let target = baseTarget + offset
            next.insert(created, at: target)
            next.assignSortOrder(at: target)
            if isLast { focus = (created.id, (part as NSString).length) }
        }
        return EditResult(lines: next, focus: focus)
    }

    func settingKind(_ kind: PageLineKind, for lineID: UUID) -> [PageEditorLine] {
        guard let index = firstIndex(where: { $0.id == lineID }), self[index].kind != kind else { return self }
        var next = self
        if kind != .task, next[index].parentID != nil {
            // Text and headings only live at the top level: move after the top-level ancestor's subtree.
            let parentByID = Dictionary(uniqueKeysWithValues: next.map { ($0.id, $0.parentID) })
            var rootID = next[index].id
            var visited: Set<UUID> = [rootID]
            while let pid = parentByID[rootID] ?? nil, parentByID[pid] != nil, visited.insert(pid).inserted {
                rootID = pid
            }
            var item = next.remove(at: index)
            item.kind = kind
            item.taskID = nil
            item.parentID = nil
            item.isStep = false
            item.task = nil
            let insertAt = next.firstIndex(where: { $0.id == rootID }).map { next.subtreeRange(at: $0).upperBound } ?? next.count
            next.insert(item, at: insertAt)
            next.assignSortOrder(at: insertAt)
            return next
        }
        next[index].kind = kind
        if kind != .task {
            next[index].taskID = nil
            next[index].parentID = nil
            next[index].isStep = false
            next[index].task = nil
        }
        return next
    }

    /// A line dragged to another place: its descendants follow it, and the lines
    /// above and below the drop point decide its new `parentID`.
    func reordered(_ ids: [UUID], movedID: UUID? = nil) -> [PageEditorLine] {
        guard ids.count == count else { return self }
        let targetID: UUID
        if let movedID, contains(where: { $0.id == movedID }) {
            targetID = movedID
        } else if case let .insert(_, id, _)? = ids.difference(from: map(\.id)).insertions.first {
            targetID = id
        } else {
            return self
        }

        guard let source = firstIndex(where: { $0.id == targetID }),
              let destInIDs = ids.firstIndex(of: targetID)
        else { return self }

        let subtree = subtreeRange(at: source)
        let subtreeIDs = Set(self[subtree].map(\.id))

        // Reject dropping a parent inside its own subtree.
        let rawAbove = destInIDs > 0 ? ids[destInIDs - 1] : nil
        let rawBelow = destInIDs + 1 < ids.count ? ids[destInIDs + 1] : nil
        if let rawAbove, let rawBelow, subtreeIDs.contains(rawAbove), subtreeIDs.contains(rawBelow) {
            return self
        }

        var remaining = self
        var moved = Array(remaining[subtree])
        remaining.removeSubrange(subtree)

        var insertAt = ids[0 ..< destInIDs].count(where: { !subtreeIDs.contains($0) })

        let newParentID: UUID?
        if moved[0].kind != .task {
            // Text and headings only live at the top level and never split a task subtree.
            while insertAt < remaining.count, remaining[insertAt].parentID != nil {
                insertAt += 1
            }
            newParentID = nil
        } else {
            let above = insertAt > 0 ? remaining[insertAt - 1] : nil
            let below = insertAt < remaining.count ? remaining[insertAt] : nil
            newParentID = Self.dropParentID(
                for: moved[0],
                above: above,
                below: below,
                in: remaining
            )
        }

        if insertAt == source, moved[0].parentID == newParentID {
            return self
        }

        moved[0].parentID = newParentID
        remaining.insert(contentsOf: moved, at: insertAt)
        remaining.assignSortOrder(at: insertAt)
        return remaining
    }

    func moving(lineID: UUID, before targetID: UUID) -> [PageEditorLine] {
        guard let source = firstIndex(where: { $0.id == lineID }),
              let target = firstIndex(where: { $0.id == targetID }), source != target
        else { return self }
        return relocated(from: source, to: source < target ? target - 1 : target)
    }

    func insertingTask(taskID: UUID, title: String, replacingOrAfter anchorID: UUID?) -> [PageEditorLine] {
        var next = self
        let anchor = anchorID.flatMap { id in next.firstIndex(where: { $0.id == id }) }
        if let idx = anchor ?? (next.isEmpty ? nil : next.count - 1), next[idx].isEmptyDraft {
            next[idx].kind = .task; next[idx].taskID = taskID; next[idx].isStep = false; next[idx].text = title
            return next
        }
        let target = anchor.map { $0 + 1 } ?? next.count
        next.insert(PageEditorLine(id: UUID(), kind: .task, text: title, sortOrder: 0, taskID: taskID), at: target)
        next.assignSortOrder(at: target)
        return next
    }

    func appendingEmptyTextLine() -> (lines: [PageEditorLine], lineID: UUID) {
        var next = self
        let created = PageEditorLine(id: UUID(), kind: .text, text: "", sortOrder: 0)
        next.append(created)
        next.assignSortOrder(at: next.count - 1)
        return (next, created.id)
    }

    /// Takes back one step. What the step left alone stays as it is now: it may have changed elsewhere since.
    func takingBack(from after: [PageEditorLine], to before: [PageEditorLine]) -> [PageEditorLine] {
        let now = Dictionary(uniqueKeysWithValues: map { ($0.id, $0) })
        let left = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
        let kept = before.compactMap { line in
            left[line.id]?.persistedFieldsEqual(line) == true ? now[line.id] : line
        }
        let known = Set(before.map(\.id)).union(left.keys)
        let combined = kept + filter { !known.contains($0.id) }
        return combined.sortedInTreeOrder()
    }

    func removing(lineID: UUID) -> [PageEditorLine] { filter { $0.id != lineID } }

    /// Removes trailing empty lines and empty unlinked headings or tasks once the caret leaves.
    func cleaningEmptyDrafts(keeping editingID: UUID?) -> [PageEditorLine] {
        var next = filter { $0.id == editingID || !$0.isEmptyDraft || $0.kind == .text }
        while let last = next.last, last.id != editingID, last.isEmptyDraft { next.removeLast() }
        return next
    }

    /// Whether two line arrays represent the same persisted document content,
    /// ignoring unsaved empty drafts and transient UI metadata.
    func hasSamePersistedContent(as other: [PageEditorLine]) -> Bool {
        let lhs = cleaningEmptyDrafts(keeping: nil)
        let rhs = other.cleaningEmptyDrafts(keeping: nil)
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).allSatisfy { a, b in
            a.id == b.id
                && a.kind == b.kind
                && a.text == b.text
                && a.taskID == b.taskID
                && a.parentID == b.parentID
                && a.isStep == b.isStep
        }
    }

    private func relocated(from source: Int, to destination: Int) -> [PageEditorLine] {
        guard source != destination else { return self }
        var next = self
        let item = next.remove(at: source)
        next.insert(item, at: destination)
        next.assignSortOrder(at: destination)
        return next
    }

    /// Computes `sortOrder` at `index` strictly among siblings sharing the same `parentID`.
    mutating func assignSortOrder(at index: Int) {
        guard indices.contains(index) else { return }
        let parent = self[index].parentID
        let prevIndex = (0 ..< index).last(where: { self[$0].parentID == parent })
        let nextIndex = ((index + 1) ..< count).first(where: { self[$0].parentID == parent })
        let before = prevIndex.map { self[$0].sortOrder }
        let after = nextIndex.map { self[$0].sortOrder }
        let placed: Double? = switch (before, after) {
        case (nil, nil): 10
        case let (a?, nil): a + 10
        case let (nil, b?): b - 10
        case let (a?, b?): { let m = (a + b) / 2; return (a < m && m < b) ? m : nil }()
        }
        if let placed {
            self[index].sortOrder = placed
        } else {
            var rank = 1
            for i in indices where self[i].parentID == parent {
                self[i].sortOrder = Double(rank) * 10
                rank += 1
            }
        }
    }

    private func sortedInTreeOrder() -> [PageEditorLine] {
        guard contains(where: { $0.parentID != nil }) else {
            return sorted { $0.sortOrder < $1.sortOrder }
        }
        let ids = Set(map(\.id))
        let grouped = Dictionary(grouping: self) { line -> UUID? in
            line.parentID.flatMap { ids.contains($0) ? $0 : nil }
        }.mapValues { group in
            group.sorted { $0.sortOrder < $1.sortOrder }
        }
        var result: [PageEditorLine] = []
        var visited: Set<UUID> = []
        func appendChildren(of parentID: UUID?) {
            for line in grouped[parentID] ?? [] where visited.insert(line.id).inserted {
                result.append(line)
                appendChildren(of: line.id)
            }
        }
        appendChildren(of: nil)
        // Append any residual cycle members in sort order so nothing is lost.
        if result.count < count {
            result += filter { !visited.contains($0.id) }.sorted { $0.sortOrder < $1.sortOrder }
        }
        return result
    }

    private static func dropParentID(
        for moved: PageEditorLine,
        above: PageEditorLine?,
        below: PageEditorLine?,
        in remaining: [PageEditorLine]
    ) -> UUID? {
        guard let above else { return nil }
        if let below, let belowParent = below.parentID {
            if belowParent == above.id || above.parentID == belowParent {
                return belowParent
            }
            let parentByID = Dictionary(uniqueKeysWithValues: remaining.map { ($0.id, $0.parentID) })
            let chain = validParentChain(from: above.parentID, upTo: belowParent, parentByID: parentByID)
            return chain.contains(moved.parentID) ? moved.parentID : belowParent
        }
        guard above.kind == .task, let aboveParent = above.parentID else { return nil }
        let parentByID = Dictionary(uniqueKeysWithValues: remaining.map { ($0.id, $0.parentID) })
        let chain = validParentChain(from: aboveParent, upTo: nil, parentByID: parentByID)
        return chain.contains(moved.parentID) ? moved.parentID : aboveParent
    }

    private static func validParentChain(
        from start: UUID?,
        upTo stop: UUID?,
        parentByID: [UUID: UUID?]
    ) -> [UUID?] {
        var chain: [UUID?] = []
        var current = start
        var visited: Set<UUID> = []
        while true {
            chain.append(current)
            if current == stop { break }
            guard let id = current, visited.insert(id).inserted, let entry = parentByID[id] else {
                if stop == nil { chain.append(nil) }
                break
            }
            current = entry
        }
        return chain
    }

    private static func slice(_ text: String, removing range: NSRange) -> (String, String, Int, Int) {
        let ns = text as NSString
        let loc = Swift.min(Swift.max(0, range.location), ns.length)
        let end = Swift.min(Swift.max(loc, range.location + range.length), ns.length)
        return (ns.substring(to: loc), ns.substring(from: end), loc, end)
    }
}
