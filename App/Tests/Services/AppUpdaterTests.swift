import XCTest
@testable import MacAppDuplicator

/// The updater as the unit-test host gets it: disabled, with no Sparkle object. No test may create an enabled one,
/// because Sparkle writes to the real `UserDefaults.standard` domain.
@MainActor
final class AppUpdaterTests: XCTestCase {
    private func sparkleKeys() -> Set<String> {
        Set(UserDefaults.standard.dictionaryRepresentation().keys.filter { $0.hasPrefix("SU") })
    }

    private func idleGate() -> UpdateGate {
        UpdateGate(hasActiveWork: { false }, hasOpenSheet: { false }, terminate: {})
    }

    private func disabledUpdater() -> AppUpdater {
        AppUpdater(isEnabled: false, gate: idleGate())
    }

    func testDisabledUpdaterCannotCheck() {
        XCTAssertFalse(disabledUpdater().canCheckForUpdates)
    }

    func testDisabledUpdaterHasAutomaticChecksOffAndIgnoresTurningThemOn() {
        let updater = disabledUpdater()
        XCTAssertFalse(updater.automaticallyChecks)
        updater.automaticallyChecks = true
        XCTAssertFalse(updater.automaticallyChecks)
    }

    func testDisabledUpdaterIgnoresEveryCallAndWritesNoSparklePreference() {
        let before = sparkleKeys()
        let updater = disabledUpdater()
        updater.start()
        updater.checkForUpdates()
        updater.automaticallyChecks = true
        updater.automaticallyChecks = false
        XCTAssertFalse(updater.canCheckForUpdates)
        XCTAssertEqual(sparkleKeys(), before)
    }

    func testWaitingToInstallFollowsTheGate() {
        let gate = UpdateGate(hasActiveWork: { true }, hasOpenSheet: { false }, terminate: {})
        let updater = AppUpdater(isEnabled: false, gate: gate)
        XCTAssertFalse(updater.isWaitingToInstall)
        XCTAssertTrue(gate.shouldPostpone(resume: {}))
        XCTAssertTrue(updater.isWaitingToInstall)
    }

    /// Both are optional protocol methods: with a signature that does not match, Sparkle would never call them and
    /// nothing else would fail.
    func testImplementsTheTwoRelaunchMethodsSparkleCalls() {
        let updater = disabledUpdater()
        for selector in ["updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:", "updaterWillRelaunchApplication:"] {
            XCTAssertTrue(updater.responds(to: NSSelectorFromString(selector)), selector)
        }
    }

    func testWaitingBannerWording() {
        XCTAssertEqual(SidebarView.updateWaitingText,
                       "Update ready. It installs when the current work is finished and open sheets are closed.")
    }
}
