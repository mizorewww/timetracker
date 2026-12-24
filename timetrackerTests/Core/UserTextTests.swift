import Testing
@testable import timetracker

struct UserTextTests {
    @Test
    func namesAreOneTrimmedLineAndNeverBlank() throws {
        #expect(try UserText.name("  Plan\n\n the\ttrip ", of: .task) == "Plan the trip")
        #expect(throws: MissingNameError.inboxItem) { try UserText.name(" \n ", of: .inboxItem) }
    }

    @Test
    func blankNotesAreStoredAsNoNote() {
        #expect(UserText.note(" \n") == nil)
        #expect(UserText.note(" first\nsecond ") == "first\nsecond")
    }
}
