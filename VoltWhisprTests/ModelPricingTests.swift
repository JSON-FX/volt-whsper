import XCTest
@testable import VoltWhispr

final class ModelPricingTests: XCTestCase {
    private func utc(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    func testHaikuCost() {
        // $1/MTok in + $5/MTok out → 1M + 1M = $6.
        let cost = ModelPricing.cost(modelID: "claude-haiku-4-5", inputTokens: 1_000_000, outputTokens: 1_000_000)
        XCTAssertEqual(cost ?? -1, 6.0, accuracy: 1e-9)
    }

    func testOpusInputOnlyCost() {
        // $5/MTok in → 2M in, 0 out = $10.
        let cost = ModelPricing.cost(modelID: "claude-opus-4-8", inputTokens: 2_000_000, outputTokens: 0)
        XCTAssertEqual(cost ?? -1, 10.0, accuracy: 1e-9)
    }

    func testFableCost() {
        // $10/MTok in + $50/MTok out.
        let cost = ModelPricing.cost(modelID: "claude-fable-5", inputTokens: 100_000, outputTokens: 20_000)
        XCTAssertEqual(cost ?? -1, 0.10 * 10 + 0.02 * 50, accuracy: 1e-9) // $1.00 + $1.00
    }

    func testUnknownModelIsUnpriced() {
        XCTAssertNil(ModelPricing.cost(modelID: "some-other-model", inputTokens: 100, outputTokens: 100))
        XCTAssertNil(ModelPricing.rate(for: "some-other-model"))
    }

    func testSonnetIntroPricingBeforeCutover() {
        // Today (2026-07-10) is inside the intro window → $2/$10.
        XCTAssertEqual(ModelPricing.rate(for: "claude-sonnet-5", on: utc(2026, 7, 10)),
                       ModelPricing.Rate(inputPerMTok: 2.00, outputPerMTok: 10.00))
    }

    func testSonnetStandardPricingAfterCutover() {
        // After 2026-08-31 → standard $3/$15.
        XCTAssertEqual(ModelPricing.rate(for: "claude-sonnet-5", on: utc(2026, 9, 2)),
                       ModelPricing.Rate(inputPerMTok: 3.00, outputPerMTok: 15.00))
    }
}
