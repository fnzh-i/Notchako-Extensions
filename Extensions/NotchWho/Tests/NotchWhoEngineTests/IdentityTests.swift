import Foundation
import Testing
@testable import NotchWhoEngine

/// NotchWho is its own app. Its profile, its Keychain key and its models folder sit under
/// its own name, never under Notchako's.
struct IdentityTests {
    @Test func storageSitsUnderNotchWhoOwnName() {
        #expect(KeychainVaultKeyStore.service == "dev.fnsh.notchwho.vault.v1")
        #expect(BiometricVault.defaultDirectory.path.hasSuffix("Library/Application Support/NotchWho"))
        #expect(NotchWhoController.modelsDirectory == InstalledModelCatalog.defaultDirectory)
        // The profile and the models share one NotchWho folder.
        #expect(NotchWhoController.modelsDirectory.deletingLastPathComponent().path == BiometricVault.defaultDirectory.path)
    }
}
