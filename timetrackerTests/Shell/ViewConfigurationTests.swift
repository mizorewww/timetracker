import Testing
@testable import timetracker
import UIKit

@MainActor
struct ViewConfigurationTests {
    /// UIKit asks for both while a section goes away, and stops the app when
    /// the answer is unbounded.
    @Test
    func unboundedSizeRequestGetsABoundedAnswer() {
        let section = TaskTreeSection(
            id: "work", categoryID: nil, title: "Work", iconName: "briefcase", colorHex: nil,
            includesInForecast: true, rootTaskIDs: []
        )
        let unbounded = CGFloat.greatestFiniteMagnitude
        let size = TaskCategoryHeaderView.configuration(for: section, isExpanded: true).makeContentView()
            .systemLayoutSizeFitting(
                CGSize(width: unbounded, height: unbounded),
                withHorizontalFittingPriority: .fittingSizeLevel,
                verticalFittingPriority: .fittingSizeLevel
            )
        #expect(size.width < 10000)
        #expect(size.height < 10000)
    }
}
