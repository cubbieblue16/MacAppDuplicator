import XCTest
@testable import MacAppDuplicator

/// The updater as the unit-test host gets it: disabled, with no Sparkle object. No test may create an enabled one,
/// because Sparkle writes to the real `UserDefaults.standard` domain.
@MainActor
final class AppUpdaterTests: XCTestCase {
    private func sparkleKeys() -> Set<String> {
        Set(UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("SU") })
    }

    func testDisabledUpdaterCannotCheck() {
        XCTAssertFalse(AppUpdater(isEnabled: false).canCheckForUpdates)
    }

    func testDisabledUpdaterHasAutomaticChecksOffAndIgnoresTurningThemOn() {
        let updater = AppUpdater(isEnabled: false)
        XCTAssertFalse(updater.automaticallyChecks)
        updater.automaticallyChecks = true
        XCTAssertFalse(updater.automaticallyChecks)
    }

    func testDisabledUpdaterIgnoresEveryCallAndWritesNoSparklePreference() {
        let before = sparkleKeys()
        let updater = AppUpdater(isEnabled: false)
        updater.start()
        updater.checkForUpdates()
        updater.automaticallyChecks = true
        updater.automaticallyChecks = false
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertEqual(sparkleKeys(), before)
    }
}
