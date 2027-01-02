import Testing
@testable import timetracker
import UIKit

/// The simulator does not deliver Escape to an app, so these run the key
/// commands themselves.
@Suite(.serialized)
@MainActor
struct SheetKeyboardTests {
    @Test
    func escapeClosesASheet() async throws {
        let editor = Editor()
        try await withSheet(editor) { sheet, host in
            // UIKit ignores a dismissal while the sheet still comes in.
            #expect(await eventually { editor.viewIfLoaded?.window != nil && sheet.isBeingPresented == false })
            try press(UIKeyCommand.inputEscape, on: sheet)
            #expect(await eventually { host.presentedViewController == nil })
        }
    }

    @Test
    func escapeAsksBeforeEditsAreLost() async throws {
        let editor = Editor()
        editor.isEdited = true
        try await withSheet(editor) { sheet, host in
            #expect(await eventually { editor.viewIfLoaded?.window != nil })
            // From a picker over the editor it only goes back.
            sheet.pushViewController(UIViewController(), animated: false)
            #expect(await eventually { editor.viewIfLoaded?.window == nil })
            try press(UIKeyCommand.inputEscape, on: sheet)
            #expect(await eventually { editor.viewIfLoaded?.window != nil && sheet.transitionCoordinator == nil })
            #expect(sheet.topViewController === editor)
            #expect(sheet.presentedViewController == nil)
            try press(UIKeyCommand.inputEscape, on: sheet)
            #expect(await eventually { sheet.presentedViewController is UIAlertController })
            #expect(host.presentedViewController === sheet)
        }
    }

    @Test
    func returnSavesOnlyWhatCanBeSaved() async throws {
        let editor = Editor()
        try await withSheet(editor) { _, _ in
            let save = try command("\r", of: editor)
            #expect(editor.canPerformAction(save, withSender: nil) == false)
            editor.isEdited = true
            try press("\r", on: editor)
            #expect(editor.saveCount == 1)
        }
    }

    private final class Editor: EditorViewController {
        var isEdited = false
        private(set) var saveCount = 0

        override var hasUnsavedChanges: Bool {
            isEdited
        }

        override var canSave: Bool {
            isEdited
        }

        override func save() {
            saveCount += 1
        }
    }

    private func command(_ input: String, of responder: UIResponder) throws -> Selector {
        try #require(responder.keyCommands?.first { $0.input == input }?.action)
    }

    private func press(_ input: String, on responder: UIResponder) throws {
        let action = try command(input, of: responder)
        try #require(responder.canPerformAction(action, withSender: nil))
        responder.perform(action, with: nil)
    }

    private func withSheet(
        _ editor: Editor,
        _ body: (SheetNavigationController, UIViewController) async throws -> Void
    ) async throws {
        let host = UIViewController()
        let window = try showInWindow(host)
        defer { window.isHidden = true }
        let sheet = SheetNavigationController(rootViewController: editor)
        host.present(sheet, animated: false)
        try await body(sheet, host)
    }
}
