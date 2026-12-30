import Foundation
import Observation

struct AppSceneFeedback: Identifiable {
    let id: UUID
    let title: String
    let message: String?
    /// What the user is asked to confirm; nil only informs.
    let confirmation: (title: String, action: () -> Void)?
    let isDestructive: Bool

    init(
        id: UUID = UUID(),
        title: String,
        message: String?,
        confirmation: (title: String, action: () -> Void)? = nil,
        isDestructive: Bool = true
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.confirmation = confirmation
        self.isDestructive = isDestructive
    }
}

@MainActor
@Observable
final class AppSceneFeedbackRouter {
    private(set) var current: AppSceneFeedback?
    @ObservationIgnored private var pending: [AppSceneFeedback] = []

    func present(_ feedback: AppSceneFeedback) {
        guard current == nil else {
            pending.append(feedback)
            return
        }
        current = feedback
    }

    func present(title: String, message: String) {
        present(AppSceneFeedback(title: title, message: message))
    }

    /// Presents a failed command's error, under the generic title unless it has one.
    func present(_ error: Error, title: String = AppStrings.localized("error.title")) {
        let dayTitle = if case let .taskUnavailable(obstacle)? = error as? TimeTrackingRepositoryError { obstacle.dayTitle } else { String?.none }
        present(title: dayTitle ?? title, message: error.localizedDescription)
    }

    /// Runs a user-initiated command and presents its failure, returning nil
    /// when it threw.
    @discardableResult
    func perform<Result>(
        title: String = AppStrings.localized("error.title"),
        _ command: () throws -> Result
    ) -> Result? {
        do {
            return try command()
        } catch {
            present(error, title: title)
            return nil
        }
    }

    func dismiss(feedbackID: UUID) {
        guard current?.id == feedbackID else { return }
        current = pending.isEmpty ? nil : pending.removeFirst()
    }
}
