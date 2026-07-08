import XCTest
@testable import VoltWhispr

final class CleanupContractTests: XCTestCase {
    func testSystemPromptIsNonEmptyAndForbidsPreamble() {
        XCTAssertFalse(CleanupPrompt.system.isEmpty)
        XCTAssertTrue(CleanupPrompt.system.contains("no preamble"))
    }

    func testCleanupErrorEquatable() {
        XCTAssertEqual(CleanupError.missingAPIKey, CleanupError.missingAPIKey)
        XCTAssertNotEqual(CleanupError.refused, CleanupError.invalidResponse)
    }
}
