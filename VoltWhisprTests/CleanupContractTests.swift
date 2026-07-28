import XCTest
@testable import VoltWhispr

final class CleanupContractTests: XCTestCase {
    func testSystemPromptIsNonEmptyAndForbidsPreamble() {
        XCTAssertFalse(CleanupPrompt.system.isEmpty)
        XCTAssertTrue(CleanupPrompt.system.contains("no preamble"))
    }

    func testCleanupErrorEquatable() {
        XCTAssertEqual(CleanupError.missingAPIKey, CleanupError.missingAPIKey)
        XCTAssertNotEqual(CleanupError.refused, CleanupError.invalidResponse)
    }

    // MARK: - Provider table coherence
    //
    // Adding a provider is meant to be a new `CloudProvider` case plus its rows
    // in the tables. These assertions fail on a half-filled row, so the gap
    // surfaces here rather than as a runtime surprise.

    func testEveryProviderHasCompleteTableEntries() {
        for provider in CloudProvider.allCases {
            XCTAssertFalse(provider.displayName.isEmpty, "\(provider.rawValue) has no display name")
            XCTAssertFalse(provider.vendorName.isEmpty, "\(provider.rawValue) has no vendor name")
            XCTAssertFalse(provider.keychainAccount.isEmpty, "\(provider.rawValue) has no keychain account")
            XCTAssertFalse(provider.builtInModels.isEmpty, "\(provider.rawValue) has no built-in models")
            XCTAssertFalse(provider.defaultModelID.isEmpty, "\(provider.rawValue) has no default model")
        }
    }

    /// Two providers sharing a Keychain account would overwrite each other's key.
    func testKeychainAccountsAreUnique() {
        let accounts = CloudProvider.allCases.map(\.keychainAccount)
        XCTAssertEqual(Set(accounts).count, accounts.count, "duplicate Keychain account: \(accounts)")
    }

    /// An unpriced model still records usage, but shows no dollar figure — so a
    /// shipped default silently losing its price is worth catching.
    func testEveryProviderDefaultModelIsPriced() {
        for provider in CloudProvider.allCases {
            XCTAssertNotNil(ModelPricing.rate(for: provider.defaultModelID),
                            "\(provider.defaultModelID) has no pricing entry")
        }
    }

    func testEveryBuiltInModelIsPriced() {
        for provider in CloudProvider.allCases {
            for model in provider.builtInModels {
                XCTAssertNotNil(ModelPricing.rate(for: model.id),
                                "\(model.id) has no pricing entry")
            }
        }
    }

    /// The engine picker must offer on-device plus exactly one entry per
    /// provider, and every case must round-trip through its stored string.
    func testEngineCasesCoverAllProvidersAndRoundTrip() {
        XCTAssertEqual(CleanupEngine.allCases.count, CloudProvider.allCases.count + 1)
        for engine in CleanupEngine.allCases {
            XCTAssertEqual(CleanupEngine(storedValue: engine.storedValue), engine)
            XCTAssertFalse(engine.displayName.isEmpty)
        }
        for provider in CloudProvider.allCases {
            XCTAssertEqual(CleanupEngine.cloud(provider).provider, provider)
        }
        XCTAssertNil(CleanupEngine.appleIntelligence.provider)
    }

    /// A provider whose rawValue collided with the on-device sentinel would be
    /// unselectable — it'd decode back as Apple Intelligence. The "none"
    /// sentinel is used both for persisting "no fallback" and as the fallback
    /// picker's tag, so a provider named "none" would be equally broken.
    func testNoProviderCollidesWithASentinelValue() {
        for provider in CloudProvider.allCases {
            XCTAssertNotEqual(provider.rawValue, CleanupEngine.appleIntelligence.storedValue)
            XCTAssertNotEqual(provider.rawValue, "none")
        }
    }

    /// Each provider builds the service matching its declared wire format.
    func testProviderBuildsServiceForItsWireFormat() {
        for provider in CloudProvider.allCases {
            let service = provider.cleanupService(apiKey: "k", model: "m", options: .init())
            switch provider.api {
            case .anthropic:
                XCTAssertTrue(service is ClaudeCleanupService, "\(provider.rawValue) built the wrong service")
            case .openAICompatible:
                XCTAssertTrue(service is OpenAICompatibleCleanupService, "\(provider.rawValue) built the wrong service")
            }
        }
    }
}
