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

    // MARK: - DeepSeek + prompt-cache split

    /// $0.14/MTok miss + $0.28/MTok out, no cache hits.
    func testDeepSeekFlashCostAllUncached() {
        let cost = ModelPricing.cost(modelID: "deepseek-v4-flash",
                                     inputTokens: 1_000_000, outputTokens: 1_000_000)
        XCTAssertEqual(cost ?? -1, 0.14 + 0.28, accuracy: 1e-9)
    }

    /// The reason the split is modelled at all: at a 96% hit rate, billing every
    /// input token at the miss rate overstates input cost by ~48x.
    func testDeepSeekCacheHitsAreBilledAtTheDiscountedRate() {
        let cost = ModelPricing.cost(modelID: "deepseek-v4-flash",
                                     inputTokens: 1_000_000,
                                     cachedInputTokens: 960_000,
                                     outputTokens: 0)
        // 40k miss @ $0.14 + 960k hit @ $0.0028
        XCTAssertEqual(cost ?? -1, 0.04 * 0.14 + 0.96 * 0.0028, accuracy: 1e-12)

        let naive = ModelPricing.cost(modelID: "deepseek-v4-flash",
                                      inputTokens: 1_000_000, outputTokens: 0)!
        XCTAssertLessThan(cost!, naive / 10)
    }

    func testDeepSeekProCost() {
        let cost = ModelPricing.cost(modelID: "deepseek-v4-pro",
                                     inputTokens: 200_000,
                                     cachedInputTokens: 100_000,
                                     outputTokens: 50_000)
        XCTAssertEqual(cost ?? -1,
                       0.1 * 0.435 + 0.1 * 0.003625 + 0.05 * 0.87,
                       accuracy: 1e-12)
    }

    /// Claude has no discounted cached rate, so cached tokens (which our
    /// requests never produce) bill at the normal input rate rather than free.
    func testClaudeCachedTokensFallBackToInputRate() {
        let split = ModelPricing.cost(modelID: "claude-haiku-4-5",
                                      inputTokens: 1_000_000,
                                      cachedInputTokens: 400_000,
                                      outputTokens: 0)
        let flat = ModelPricing.cost(modelID: "claude-haiku-4-5",
                                     inputTokens: 1_000_000, outputTokens: 0)
        XCTAssertEqual(split ?? -1, flat ?? -2, accuracy: 1e-12)
        XCTAssertEqual(split ?? -1, 1.0, accuracy: 1e-12)
    }

    /// A provider reporting more cached than total input must not produce a
    /// negative uncached count (which would refund the user).
    func testCachedTokensClampToTotalInput() {
        let cost = ModelPricing.cost(modelID: "deepseek-v4-flash",
                                     inputTokens: 1_000,
                                     cachedInputTokens: 5_000,
                                     outputTokens: 0)
        XCTAssertEqual(cost ?? -1, 0.001 * 0.0028, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(cost ?? -1, 0)
    }

    /// Omitting `cachedInputTokens` must price exactly as the pre-cache-split
    /// signature did, so historical Claude figures don't shift.
    func testOmittingCachedTokensMatchesLegacyPricing() {
        for model in ["claude-haiku-4-5", "claude-opus-4-8", "claude-fable-5"] {
            let cost = ModelPricing.cost(modelID: model, inputTokens: 250_000, outputTokens: 80_000)
            let rate = ModelPricing.rate(for: model)!
            XCTAssertEqual(cost ?? -1,
                           0.25 * rate.inputPerMTok + 0.08 * rate.outputPerMTok,
                           accuracy: 1e-9)
        }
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
