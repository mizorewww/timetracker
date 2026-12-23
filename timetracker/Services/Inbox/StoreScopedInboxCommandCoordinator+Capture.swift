import Foundation
import SwiftData

extension StoreScopedInboxCommandCoordinator {
    func add(title: String) throws -> InboxMutationOutcome {
        try withFreshLockedContext { context in
            guard try title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  let item = try add(
                      title: title,
                      existingItems: openItems(context: context),
                      context: context,
                      deviceID: deviceID
                  )
            else {
                return InboxMutationOutcome(affectedItemIDs: [], didMutate: false)
            }
            return InboxMutationOutcome(affectedItemIDs: [item.id], didMutate: true)
        }
    }
}
