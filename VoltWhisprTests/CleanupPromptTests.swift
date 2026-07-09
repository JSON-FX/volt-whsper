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

    func testSystemPromptEnablesSmartFormatting() {
        XCTAssertTrue(CleanupPrompt.system.contains("bullet"))
    }

    func testStyleClauseFaithfulIsEmpty() {
        XCTAssertEqual(CleanupPrompt.styleClause(.faithful), "")
    }

    func testStyleClauseProfessionalMentionsProfessional() {
        XCTAssertTrue(CleanupPrompt.styleClause(.professional).contains("professional"))
    }

    func testStyleClauseFriendlyMentionsFriendly() {
        XCTAssertTrue(CleanupPrompt.styleClause(.friendly).lowercased().contains("friendly"))
    }

    func testStyleClauseConciseMentionsConcise() {
        XCTAssertTrue(CleanupPrompt.styleClause(.concise).lowercased().contains("concise"))
    }

    func testStyleClauseFormalMentionsFormal() {
        XCTAssertTrue(CleanupPrompt.styleClause(.formal).contains("formal"))
    }
}
