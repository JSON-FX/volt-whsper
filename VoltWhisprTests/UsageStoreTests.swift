import XCTest
@testable import VoltWhispr

@MainActor
final class UsageStoreTests: XCTestCase {
    private func makeTempURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func rec(_ model: String = "claude-haiku-4-5", cost: Double? = 0.01) -> UsageRecord {
        UsageRecord(modelID: model, inputTokens: 100, outputTokens: 50, costUSD: cost)
    }

    func testRecordInsertsNewestFirstAndPersists() {
        let url = makeTempURL()
        let store = UsageStore(url: url)
        store.record(rec("a"))
        store.record(rec("b"))
        XCTAssertEqual(store.records.map(\.modelID), ["b", "a"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testSecondInstanceLoadsWhatFirstSaved() {
        let url = makeTempURL()
        let store1 = UsageStore(url: url)
        store1.record(rec("a"))
        store1.record(rec("b"))

        let store2 = UsageStore(url: url)
        // Compare by id (iso8601 date encoding truncates sub-second precision,
        // same as HistoryStoreTests).
        XCTAssertEqual(store2.records.map(\.id), store1.records.map(\.id))
        XCTAssertEqual(store2.records.first?.costUSD, 0.01)
    }

    func testClearAllEmptiesAndPersists() {
        let url = makeTempURL()
        let store = UsageStore(url: url)
        store.record(rec())
        store.clearAll()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(UsageStore(url: url).records.isEmpty)
    }

    func testUnpricedRecordRoundTrips() {
        let url = makeTempURL()
        let store = UsageStore(url: url)
        store.record(rec("mystery-model", cost: nil))
        XCTAssertNil(UsageStore(url: url).records.first?.costUSD)
    }

    func testCorruptFileYieldsEmpty() throws {
        let url = makeTempURL()
        try "not valid json".data(using: .utf8)!.write(to: url)
        XCTAssertTrue(UsageStore(url: url).records.isEmpty)
    }
}
