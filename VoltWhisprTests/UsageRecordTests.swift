import XCTest
@testable import VoltWhispr

final class UsageRecordTests: XCTestCase {
    /// Records written before multi-provider support have no `providerID` and
    /// no `cachedInputTokens`. They must still decode — otherwise the whole
    /// usage history fails to load and the user's spend history vanishes.
    func testDecodesLegacyRecordWithoutProviderOrCacheFields() throws {
        let legacy = #"""
        {"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":770000000,
         "modelID":"claude-haiku-4-5","inputTokens":100,"outputTokens":50,"costUSD":0.01}
        """#
        let decoder = JSONDecoder()
        let record = try decoder.decode(UsageRecord.self, from: Data(legacy.utf8))

        XCTAssertEqual(record.modelID, "claude-haiku-4-5")
        XCTAssertEqual(record.inputTokens, 100)
        XCTAssertEqual(record.outputTokens, 50)
        XCTAssertEqual(record.costUSD, 0.01)
        // Every pre-existing record was Claude with no prompt caching, so these
        // defaults are exact rather than merely safe.
        XCTAssertEqual(record.providerID, CloudProvider.claude.rawValue)
        XCTAssertEqual(record.cachedInputTokens, 0)
    }

    /// A legacy record with a null cost still decodes (unpriced model).
    func testDecodesLegacyRecordWithNullCost() throws {
        let legacy = #"""
        {"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":770000000,
         "modelID":"mystery","inputTokens":10,"outputTokens":5,"costUSD":null}
        """#
        let record = try JSONDecoder().decode(UsageRecord.self, from: Data(legacy.utf8))
        XCTAssertNil(record.costUSD)
    }

    func testRoundTripsNewFields() throws {
        let record = UsageRecord(providerID: CloudProvider.deepseek.rawValue,
                                 modelID: "deepseek-v4-flash",
                                 inputTokens: 1000, cachedInputTokens: 960, outputTokens: 45,
                                 costUSD: 0.0001)
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(UsageRecord.self, from: data), record)
    }

    /// `totalTokens` counts input once — cached tokens are a subset of input,
    /// not an addition to it.
    func testTotalTokensDoesNotDoubleCountCachedInput() {
        let record = UsageRecord(modelID: "deepseek-v4-flash",
                                 inputTokens: 1000, cachedInputTokens: 960, outputTokens: 40,
                                 costUSD: nil)
        XCTAssertEqual(record.totalTokens, 1040)
    }
}
