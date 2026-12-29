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
    var isStep = false
    var task: Task?

    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isEmptyDraft: Bool { taskID == nil && isBlank }

    func persistedFieldsEqual(_ other: PageEditorLine) -> Bool {
        id == other.id && kind == other.kind && text == other.text
            && sortOrder == other.sortOrder && taskID == other.taskID && isStep == other.isStep
    }
}

extension [PageEditorLine] {
    struct EditResult {
        var lines: [PageEditorLine]
        var focus: (id: UUID, offset: Int)
    }

    func splitting(lineID: UUID, replacing utf16Range: NSRange) -> EditResult? {
        guard let index = firstIndex(where: { $0.id == lineID }) else { return nil }
        var next = self
        let line = next[index]

        if line.kind != .text, line.isEmptyDraft {
            next[index].kind = .text
            next[index].text = ""
            return EditResult(lines: next, focus: (line.id, 0))
        }

        let (head, tail, loc, end) = Self.slice(line.text, removing: utf16Range)
        if loc == 0, end == 0, !line.isBlank {
            next.insert(PageEditorLine(id: UUID(), kind: .text, text: "", sortOrder: 0), at: index)
            next.assignSortOrder(at: index)
            return EditResult(lines: next, focus: (line.id, 0))
        }

        if line.taskID == nil || !head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next[index].text = head
        }
        // Text follows a heading; a list of tasks goes on.
        let created = PageEditorLine(id: UUID(), kind: line.kind == .heading ? .text : line.kind, text: tail, sortOrder: 0)
        next.insert(created, at: index + 1)
        next.assignSortOrder(at: index + 1)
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
        if next[index].kind != .text {
            next[index].kind = .text
            next[index].taskID = nil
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

        var focus = (line.id, 0)
        for (offset, part) in parts.dropFirst().enumerated() {
            let isLast = offset == parts.count - 2
            let created = PageEditorLine(id: UUID(), kind: line.kind, text: isLast ? part + suffix : part, sortOrder: 0)
            let target = index + 1 + offset
            next.insert(created, at: target)
            next.assignSortOrder(at: target)
            if isLast { focus = (created.id, (part as NSString).length) }
        }
        return EditResult(lines: next, focus: focus)
    }

    func settingKind(_ kind: PageLineKind, for lineID: UUID) -> [PageEditorLine] {
        guard let index = firstIndex(where: { $0.id == lineID }), self[index].kind != kind else { return self }
        var next = self
        next[index].kind = kind
        if kind != .task { next[index].taskID = nil; next[index].isStep = false; next[index].task = nil }
        return next
    }

    /// One line moved; the others keep their `sortOrder`.
    func reordered(_ ids: [UUID]) -> [PageEditorLine] {
        guard case let .insert(destination, id, _)? = ids.difference(from: map(\.id)).insertions.first,
              let source = firstIndex(where: { $0.id == id }), indices.contains(destination)
        else { return self }
        return relocated(from: source, to: destination)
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
        return (kept + filter { !known.contains($0.id) }).sorted { $0.sortOrder < $1.sortOrder }
    }

    func removing(lineID: UUID) -> [PageEditorLine] { filter { $0.id != lineID } }

    /// Removes trailing empty lines and empty unlinked headings or tasks once the caret leaves.
    func cleaningEmptyDrafts(keeping editingID: UUID?) -> [PageEditorLine] {
        var next = filter { $0.id == editingID || !$0.isEmptyDraft || $0.kind == .text }
        while let last = next.last, last.id != editingID, last.isEmptyDraft { next.removeLast() }
        return next
    }

    private func relocated(from source: Int, to destination: Int) -> [PageEditorLine] {
        guard source != destination else { return self }
        var next = self
        let item = next.remove(at: source)
        next.insert(item, at: destination)
        next.assignSortOrder(at: destination)
        return next
    }

    mutating func assignSortOrder(at index: Int) {
        guard indices.contains(index) else { return }
        let before = index > 0 ? self[index - 1].sortOrder : nil
        let after = index + 1 < count ? self[index + 1].sortOrder : nil
        let placed: Double? = switch (before, after) {
        case (nil, nil): 10
        case let (a?, nil): a + 10
        case let (nil, b?): b - 10
        case let (a?, b?): { let m = (a + b) / 2; return (a < m && m < b) ? m : nil }()
        }
        if let placed { self[index].sortOrder = placed }
        else { for i in indices { self[i].sortOrder = Double(i + 1) * 10 } }
    }

    private static func slice(_ text: String, removing range: NSRange) -> (String, String, Int, Int) {
        let ns = text as NSString
        let loc = Swift.min(Swift.max(0, range.location), ns.length)
        let end = Swift.min(Swift.max(loc, range.location + range.length), ns.length)
        return (ns.substring(to: loc), ns.substring(from: end), loc, end)
    }
}
