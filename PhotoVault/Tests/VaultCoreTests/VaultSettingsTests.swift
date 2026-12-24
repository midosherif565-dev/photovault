import XCTest
@testable import VaultCore

final class VaultSettingsTests: XCTestCase {

    func testAFreshInstallNeverDeletesOriginals() {
        let settings = Fixture.makeSettings()
        XCTAssertFalse(settings.deleteOriginalsAfterImport)
        XCTAssertFalse(settings.biometricsEnabled)
        XCTAssertEqual(settings.autoLockSeconds, 60)
    }

    func testTheSwitchesAreRemembered() {
        let name = "VaultTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)

        let first = VaultSettings(defaults: defaults)
        first.deleteOriginalsAfterImport = true
        first.biometricsEnabled = true
        first.autoLockSeconds = 0

        let second = VaultSettings(defaults: defaults)
        XCTAssertTrue(second.deleteOriginalsAfterImport)
        XCTAssertTrue(second.biometricsEnabled)
        XCTAssertEqual(second.autoLockSeconds, 0,
                       "lock immediately is a real setting, not a missing one")

        defaults.removePersistentDomain(forName: name)
    }
}
