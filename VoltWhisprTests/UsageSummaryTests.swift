import XCTest
@testable import VoltWhispr

final class UsageSummaryTests: XCTestCase {
    private func rec(_ model: String, in inTok: Int, out outTok: Int, cost: Double?, date: Date = Date()) -> UsageRecord {
        UsageRecord(date: date, modelID: model, inputTokens: inTok, outputTokens: outTok, costUSD: cost)
    }

    private var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func utc(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var comps = DateComponents(); comps.year = y; comps.month = m; comps.day = d
        comps.timeZone = TimeZone(identifier: "UTC")
        return utcCalendar.date(from: comps)!
    }

    func testTotalsSumTokensAndExcludeUnpricedFromCost() {
        let recs = [rec("a", in: 100, out: 50, cost: 0.5),
                    rec("b", in: 200, out: 100, cost: nil)]
        let t = UsageSummary.totals(recs)
        XCTAssertEqual(t.cost, 0.5, accuracy: 1e-9)   // unpriced excluded from cost…
        XCTAssertEqual(t.inputTokens, 300)            // …but counted in tokens
        XCTAssertEqual(t.outputTokens, 150)
        XCTAssertEqual(t.count, 2)
        XCTAssertTrue(t.hasUnpriced)
    }

    func testByModelGroupsAndSortsByCostDescending() {
        let recs = [rec("cheap", in: 10, out: 10, cost: 0.1),
                    rec("pricey", in: 10, out: 10, cost: 1.0),
                    rec("cheap", in: 10, out: 10, cost: 0.1)]
        let models = UsageSummary.byModel(recs)
        XCTAssertEqual(models.map(\.modelID), ["pricey", "cheap"])
        let cheap = models.first { $0.modelID == "cheap" }
        XCTAssertEqual(cheap?.count, 2)
        XCTAssertEqual(cheap?.cost ?? -1, 0.2, accuracy: 1e-9)
    }

    func testCurrentMonthFiltersToSameCalendarMonth() {
        let now = utc(2026, 7, 10)
        let thisMonth = rec("a", in: 1, out: 1, cost: 0, date: utc(2026, 7, 1))
        let lastMonth = rec("a", in: 1, out: 1, cost: 0, date: utc(2026, 6, 30))
        let filtered = UsageSummary.currentMonth([thisMonth, lastMonth], now: now, calendar: utcCalendar)
        XCTAssertEqual(filtered.map(\.id), [thisMonth.id])
    }
}
