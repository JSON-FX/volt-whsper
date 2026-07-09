import XCTest
@testable import VoltWhispr

final class CleanupPromptTests: XCTestCase {
    func testVocabularyClauseEmptyWhenNoTerms() {
        XCTAssertEqual(CleanupPrompt.vocabularyClause([]), "")
    }

    func testVocabularyClauseListsTerms() {
        let clause = CleanupPrompt.vocabularyClause(["FI", "NO", "downstream registration"])
        XCTAssertTrue(clause.contains("FI"))
        XCTAssertTrue(clause.contains("downstream registration"))
        // It must instruct reconstruction, not mere presence.
        XCTAssertTrue(clause.lowercased().contains("terms"))
    }
}
