import XCTest
@testable import VoltWhispr

final class AppContextTests: XCTestCase {
    func testMakeKeepsFieldsAndReportsBundle() {
        let ctx = AppContext.make(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                                  focused: "  hey Jayson  ", surrounding: "thread text")
        XCTAssertEqual(ctx?.appName, "Slack")
        XCTAssertEqual(ctx?.bundleID, "com.tinyspeck.slackmacgap")
        XCTAssertEqual(ctx?.focusedText, "hey Jayson")     // trimmed
        XCTAssertEqual(ctx?.surroundingText, "thread text")
    }

    func testMakeTruncatesToBudget() {
        let long = String(repeating: "a", count: 5000)
        let ctx = AppContext.make(appName: "X", bundleID: "b", focused: long, surrounding: long, budget: 100)
        XCTAssertEqual(ctx?.focusedText.count, 100)
        XCTAssertEqual(ctx?.surroundingText.count, 100)
    }

    func testMakeReturnsNilWhenNothingUseful() {
        XCTAssertNil(AppContext.make(appName: "X", bundleID: "b", focused: "   ", surrounding: "\n\t"))
    }
}
