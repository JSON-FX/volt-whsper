import Foundation
import Speech

enum ProvisionError: Error, Equatable {
    case unsupported
    case downloadFailed(String)
}

/// Seam over `AssetInventory` so provisioning policy is unit-testable.
/// `Sendable` so `SpeechModelProvisioner` can be held as `@MainActor` state and
/// its `ensureInstalled` awaited across the actor boundary (Task 4's engine).
/// Production conformers (`SystemSpeechAssetInventory`, `AssetInstallationRequest`)
/// are already `Sendable`.
protocol SpeechAssetInventory: Sendable {
    func status(for modules: [any SpeechModule]) async -> AssetInventory.Status
    func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling?
}

protocol SpeechAssetInstalling: Sendable {
    func downloadAndInstall() async throws
}

/// Production adapter backed by the real `AssetInventory`.
struct SystemSpeechAssetInventory: SpeechAssetInventory {
    func status(for modules: [any SpeechModule]) async -> AssetInventory.Status {
        await AssetInventory.status(forModules: modules)
    }
    func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling? {
        try await AssetInventory.assetInstallationRequest(supporting: modules)
    }
}

extension AssetInstallationRequest: SpeechAssetInstalling {}

/// Ensures the on-device speech model for the given modules is installed,
/// downloading it once if the OS supports it but hasn't fetched it yet.
struct SpeechModelProvisioner {
    let inventory: SpeechAssetInventory
    init(inventory: SpeechAssetInventory = SystemSpeechAssetInventory()) { self.inventory = inventory }

    func ensureInstalled(for modules: [any SpeechModule]) async throws {
        switch await inventory.status(for: modules) {
        case .installed:
            return
        case .supported, .downloading:
            guard let request = try? await inventory.installationRequest(for: modules) else {
                throw ProvisionError.unsupported
            }
            do { try await request.downloadAndInstall() }
            catch { throw ProvisionError.downloadFailed(error.localizedDescription) }
        case .unsupported:
            throw ProvisionError.unsupported
        @unknown default:
            throw ProvisionError.unsupported
        }
    }
}
