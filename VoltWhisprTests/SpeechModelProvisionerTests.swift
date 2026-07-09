import XCTest
import Speech
@testable import VoltWhispr

final class SpeechModelProvisionerTests: XCTestCase {
    // @unchecked Sendable: the seam protocols now refine Sendable (so the
    // production provisioner can cross actor boundaries). These mocks hold
    // mutable state but are only ever touched serially within a single async
    // test, so unchecked conformance is safe.
    final class MockInventory: SpeechAssetInventory, @unchecked Sendable {
        var statusToReturn: AssetInventory.Status
        var installer: MockInstaller?
        init(_ s: AssetInventory.Status, installer: MockInstaller? = nil) {
            self.statusToReturn = s; self.installer = installer
        }
        func status(for modules: [any SpeechModule]) async -> AssetInventory.Status { statusToReturn }
        func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling? { installer }
    }
    final class MockInstaller: SpeechAssetInstalling, @unchecked Sendable {
        private(set) var installed = false
        var error: Error?
        func downloadAndInstall() async throws { if let error { throw error }; installed = true }
    }

    func testInstalledSkipsDownload() async throws {
        let inv = MockInventory(.installed, installer: MockInstaller())
        try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: [])
        XCTAssertFalse(inv.installer!.installed)  // no download needed
    }

    func testSupportedTriggersDownload() async throws {
        let installer = MockInstaller()
        let inv = MockInventory(.supported, installer: installer)
        try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: [])
        XCTAssertTrue(installer.installed)
    }

    func testUnsupportedThrows() async {
        let inv = MockInventory(.unsupported)
        do { try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: []); XCTFail() }
        catch { XCTAssertEqual(error as? ProvisionError, .unsupported) }
    }

    func testNilInstallationRequestThrowsUnsupported() async {
        let inv = MockInventory(.supported, installer: nil)
        do { try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: []); XCTFail() }
        catch { XCTAssertEqual(error as? ProvisionError, .unsupported) }
    }

    func testDownloadFailureThrowsDownloadFailed() async {
        let installer = MockInstaller()
        installer.error = NSError(domain: "test", code: 1)
        let inv = MockInventory(.supported, installer: installer)
        do { try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: []); XCTFail() }
        catch {
            guard let provisionError = error as? ProvisionError else { XCTFail("expected ProvisionError, got \(error)"); return }
            if case .downloadFailed = provisionError {} else { XCTFail() }
        }
    }
}
