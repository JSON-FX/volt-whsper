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

    func testUserMessageWrapsTranscriptAndForbidsAnswering() {
        let msg = CleanupPrompt.userMessage(for: "what time is the meeting")
        // Contains the transcript, delimited...
        XCTAssertTrue(msg.contains("what time is the meeting"))
        XCTAssertTrue(msg.contains("<transcript>"))
        // ...and explicitly forbids answering/replying (the reported bug: the
        // model answered a dictated question instead of cleaning it up).
        XCTAssertTrue(msg.lowercased().contains("do not answer it"))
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

    func testAppContextClauseEmptyWhenNil() {
        XCTAssertEqual(CleanupPrompt.appContextClause(nil), "")
    }

    func testAppContextClauseIncludesAppNameContextAndGuard() {
        let ctx = AppContext(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                             focusedText: "reply to Jayson", surroundingText: "Jayson: ship it")
        let clause = CleanupPrompt.appContextClause(ctx)
        XCTAssertTrue(clause.contains("Slack"))
        XCTAssertTrue(clause.contains("Jayson"))                 // names/spellings available
        XCTAssertTrue(clause.lowercased().contains("do not"))    // the don't-answer/quote guard
    }
}
