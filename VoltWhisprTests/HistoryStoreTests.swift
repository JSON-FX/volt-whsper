import XCTest
@testable import VoltWhispr

@MainActor
final class HistoryStoreTests: XCTestCase {
    private func makeTempURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testAddInsertsNewestFirstAndPersists() {
        let url = makeTempURL()
        let store = HistoryStore(url: url)
        store.add("first")
        store.add("second")
        XCTAssertEqual(store.records.map(\.text), ["second", "first"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testTotalWords() {
        let url = makeTempURL()
        let store = HistoryStore(url: url)
        store.add("one two three")
        store.add("four five")
        XCTAssertEqual(store.totalWords, 5)
    }

    func testSecondInstanceLoadsWhatFirstSaved() {
        let url = makeTempURL()
        let store1 = HistoryStore(url: url)
        store1.add("hello world")
        store1.add("second entry")

        let store2 = HistoryStore(url: url)
        XCTAssertEqual(store2.records.map(\.text), ["second entry", "hello world"])
        // Compare by id, not full `Equatable` equality: `.iso8601` date encoding
        // truncates to whole-second precision, so a round-tripped record's
        // `date` legitimately differs from the in-memory original at the
        // sub-second level (irrelevant for a dictation timestamp, which is
        // only ever displayed to the minute).
        XCTAssertEqual(store2.records.map(\.id), store1.records.map(\.id))
    }

    func testDeleteRemovesAndPersists() {
        let url = makeTempURL()
        let store = HistoryStore(url: url)
        store.add("keep me")
        store.add("delete me")
        guard let toDelete = store.records.first(where: { $0.text == "delete me" }) else {
            return XCTFail("expected a record to delete")
        }
        store.delete(toDelete.id)
        XCTAssertEqual(store.records.map(\.text), ["keep me"])

        let reloaded = HistoryStore(url: url)
        XCTAssertEqual(reloaded.records.map(\.text), ["keep me"])
    }

    func testEmptyOrWhitespaceTextIsSkipped() {
        let url = makeTempURL()
        let store = HistoryStore(url: url)
        store.add("")
        store.add("   \n\t  ")
        XCTAssertTrue(store.records.isEmpty)
    }

    func testClearAllEmptiesAndPersists() {
        let url = makeTempURL()
        let store = HistoryStore(url: url)
        store.add("one")
        store.add("two")
        store.clearAll()
        XCTAssertTrue(store.records.isEmpty)

        let reloaded = HistoryStore(url: url)
        XCTAssertTrue(reloaded.records.isEmpty)
    }

    func testMissingFileYieldsEmptyHistory() {
        let url = makeTempURL()   // never written to
        let store = HistoryStore(url: url)
        XCTAssertTrue(store.records.isEmpty)
    }

    func testCorruptFileYieldsEmptyHistory() throws {
        let url = makeTempURL()
        try "not valid json".data(using: .utf8)!.write(to: url)
        let store = HistoryStore(url: url)
        XCTAssertTrue(store.records.isEmpty)
    }
}
