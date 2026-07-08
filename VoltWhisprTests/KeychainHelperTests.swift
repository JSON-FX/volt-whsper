import XCTest
@testable import VoltWhispr

final class KeychainHelperTests: XCTestCase {
    private func makeHelper() -> KeychainHelper {
        // Unique service per test run so we never clobber real data.
        KeychainHelper(service: "com.voltcontent.voltwhispr.tests.\(UUID().uuidString)",
                       account: "api-key")
    }

    func testSaveThenReadReturnsSameValue() {
        let helper = makeHelper()
        defer { helper.deleteAPIKey() }
        XCTAssertTrue(helper.save("sk-ant-test-123"))
        XCTAssertEqual(helper.readAPIKey(), "sk-ant-test-123")
    }

    func testSaveOverwritesExisting() {
        let helper = makeHelper()
        defer { helper.deleteAPIKey() }
        helper.save("first")
        helper.save("second")
        XCTAssertEqual(helper.readAPIKey(), "second")
    }

    func testDeleteRemovesKey() {
        let helper = makeHelper()
        helper.save("to-delete")
        XCTAssertTrue(helper.deleteAPIKey())
        XCTAssertNil(helper.readAPIKey())
    }

    func testReadMissingReturnsNil() {
        let helper = makeHelper()
        XCTAssertNil(helper.readAPIKey())
    }
}
