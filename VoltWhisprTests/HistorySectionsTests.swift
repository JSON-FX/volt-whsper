import XCTest
@testable import VoltWhispr

final class HistorySectionsTests: XCTestCase {
    private let calendar = Calendar.current

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testGroupsIntoTodayYesterdayAndOlderSectionsNewestFirst() {
        let now = date(2026, 7, 9, 15, 0)
        let todayEarly = DictationRecord(text: "today early", date: date(2026, 7, 9, 9, 0))
        let todayLate = DictationRecord(text: "today late", date: date(2026, 7, 9, 14, 0))
        let yesterday = DictationRecord(text: "yesterday entry", date: date(2026, 7, 8, 10, 0))
        let older = DictationRecord(text: "older entry", date: date(2026, 1, 15, 8, 30))

        // Deliberately scrambled input order — grouping/sorting must not depend on it.
        let records = [yesterday, todayEarly, older, todayLate]
        let sections = HistorySections.make(from: records, now: now, calendar: calendar)

        XCTAssertEqual(sections.map(\.title), ["Today", "Yesterday", "January 15, 2026"])
        XCTAssertEqual(sections[0].records.map(\.text), ["today late", "today early"])
        XCTAssertEqual(sections[1].records.map(\.text), ["yesterday entry"])
        XCTAssertEqual(sections[2].records.map(\.text), ["older entry"])
    }

    func testEmptyRecordsProduceNoSections() {
        XCTAssertTrue(HistorySections.make(from: [], now: Date(), calendar: calendar).isEmpty)
    }

    func testSectionIDIsISODayString() {
        let now = date(2026, 7, 9)
        let record = DictationRecord(text: "hi", date: date(2026, 7, 9, 8, 0))
        let sections = HistorySections.make(from: [record], now: now, calendar: calendar)
        XCTAssertEqual(sections.first?.id, "2026-07-09")
    }

    func testMultipleRecordsSameOlderDayShareASectionNewestFirst() {
        let now = date(2026, 7, 9)
        let earlier = DictationRecord(text: "earlier", date: date(2026, 3, 1, 8, 0))
        let later = DictationRecord(text: "later", date: date(2026, 3, 1, 20, 0))
        let sections = HistorySections.make(from: [earlier, later], now: now, calendar: calendar)

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].title, "March 1, 2026")
        XCTAssertEqual(sections[0].records.map(\.text), ["later", "earlier"])
    }
}
