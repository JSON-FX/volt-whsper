import XCTest
@testable import VoltWhispr

final class KeychainHelperTests: XCTestCase {
    private func makeHelper() -> KeychainHelper {
        // Unique service per test run so we never clobber real data.
        KeychainHelper(service: "com.voltcontent.voltwhispr.tests.\(UUID().uuidString)")
    }

    private func cleanUp(_ helper: KeychainHelper) {
        for provider in CloudProvider.allCases { helper.deleteAPIKey(for: provider) }
    }

    func testSaveThenReadReturnsSameValue() {
        let helper = makeHelper()
        defer { cleanUp(helper) }
        XCTAssertTrue(helper.save("sk-ant-test-123", for: .claude))
        XCTAssertEqual(helper.apiKey(for: .claude), "sk-ant-test-123")
    }

    func testSaveOverwritesExisting() {
        let helper = makeHelper()
        defer { cleanUp(helper) }
        helper.save("first", for: .claude)
        helper.save("second", for: .claude)
        XCTAssertEqual(helper.apiKey(for: .claude), "second")
    }

    func testDeleteRemovesKey() {
        let helper = makeHelper()
        helper.save("to-delete", for: .claude)
        XCTAssertTrue(helper.deleteAPIKey(for: .claude))
        XCTAssertNil(helper.apiKey(for: .claude))
    }

    func testReadMissingReturnsNil() {
        let helper = makeHelper()
        XCTAssertNil(helper.apiKey(for: .claude))
    }

    /// The point of per-provider accounts: keys coexist rather than overwriting
    /// each other, so switching engines needs no re-entry.
    func testProvidersHaveIndependentKeys() {
        let helper = makeHelper()
        defer { cleanUp(helper) }
        helper.save("sk-ant-claude", for: .claude)
        helper.save("sk-deepseek", for: .deepseek)
        XCTAssertEqual(helper.apiKey(for: .claude), "sk-ant-claude")
        XCTAssertEqual(helper.apiKey(for: .deepseek), "sk-deepseek")
    }

    /// Deleting one provider's key must not touch another's.
    func testDeleteIsScopedToOneProvider() {
        let helper = makeHelper()
        defer { cleanUp(helper) }
        helper.save("sk-ant-claude", for: .claude)
        helper.save("sk-deepseek", for: .deepseek)
        helper.deleteAPIKey(for: .deepseek)
        XCTAssertEqual(helper.apiKey(for: .claude), "sk-ant-claude")
        XCTAssertNil(helper.apiKey(for: .deepseek))
    }

    func testHasKeyReflectsPresenceWithoutReadingSecret() {
        let helper = makeHelper()
        defer { cleanUp(helper) }
        XCTAssertFalse(helper.hasKey(for: .deepseek))
        helper.save("sk-deepseek", for: .deepseek)
        XCTAssertTrue(helper.hasKey(for: .deepseek))
        XCTAssertFalse(helper.hasKey(for: .claude))
    }

    /// Claude's account name is the one the single-provider build wrote. If it
    /// ever changes, every existing user silently loses their saved key.
    func testClaudeKeychainAccountIsUnchangedFromSingleProviderBuild() {
        XCTAssertEqual(CloudProvider.claude.keychainAccount, "anthropic-api-key")
    }
}
