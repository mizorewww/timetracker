import Foundation

nonisolated enum SortedUUIDArrayIndex {
    static func buildIndex<Element: PersistentUUIDModel>(
        for elements: [Element]
    ) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: elements.indices.map {
            (elements[$0].id, $0)
        })
    }

    static func insertionIndex<Element>(
        for element: Element,
        in elements: [Element],
        orderedBy precedes: (Element, Element) -> Bool
    ) -> Int {
        var lowerBound = elements.startIndex
        var upperBound = elements.endIndex
        while lowerBound < upperBound {
            let middle = lowerBound + elements.distance(from: lowerBound, to: upperBound) / 2
            if precedes(elements[middle], element) {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return lowerBound
    }

    static func reindex<Element: PersistentUUIDModel>(
        _ elements: [Element],
        indexByID: inout [UUID: Int],
        from startIndex: Int
    ) {
        guard startIndex < elements.count else { return }
        for index in startIndex ..< elements.count {
            indexByID[elements[index].id] = index
        }
    }

    static func remove<Element: PersistentUUIDModel>(
        ids: Set<UUID>,
        from elements: inout [Element],
        indexByID: inout [UUID: Int]
    ) {
        let indices = ids.compactMap { indexByID[$0] }.sorted(by: >)
        guard let firstChangedIndex = indices.last else { return }
        for index in indices {
            elements.remove(at: index)
        }
        for id in ids {
            indexByID.removeValue(forKey: id)
        }
        reindex(elements, indexByID: &indexByID, from: firstChangedIndex)
    }

    static func insert<Element: PersistentUUIDModel>(
        _ insertedElements: [Element],
        into elements: inout [Element],
        indexByID: inout [UUID: Int],
        orderedBy precedes: (Element, Element) -> Bool
    ) {
        for element in insertedElements {
            let index = insertionIndex(for: element, in: elements, orderedBy: precedes)
            elements.insert(element, at: index)
            reindex(elements, indexByID: &indexByID, from: index)
        }
    }
}
