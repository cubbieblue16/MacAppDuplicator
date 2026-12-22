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
        UpdateGate(hasActiveWork: { false }, hasOpenSheet: { false }, hasModalWindow: { false }, terminate: {})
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
        let gate = UpdateGate(hasActiveWork: { true }, hasOpenSheet: { false }, hasModalWindow: { false }, terminate: {})
        let updater = AppUpdater(isEnabled: false, gate: gate)
        XCTAssertFalse(updater.isWaitingToInstall)
        XCTAssertTrue(gate.shouldPostpone(resume: {}))
        XCTAssertTrue(updater.isWaitingToInstall)
    }

    /// All are optional protocol methods: with a signature that does not match, Sparkle would never call them and
    /// nothing else would fail.
    func testImplementsTheDelegateMethodsSparkleCalls() {
        let updater = disabledUpdater()
        for selector in ["allowedSystemProfileKeysForUpdater:",
                         "updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:",
                         "updaterWillRelaunchApplication:", "updater:didAbortWithError:"] {
            XCTAssertTrue(updater.responds(to: NSSelectorFromString(selector)), selector)
        }
    }

    /// Called through the runtime, because an `SPUUpdater` cannot be made here; the method does not read it.
    func testAnAbortReportedBySparkleReachesTheGate() {
        let gate = UpdateGate(hasActiveWork: { true }, hasOpenSheet: { false }, hasModalWindow: { false }, terminate: {})
        let updater = AppUpdater(isEnabled: false, gate: gate)
        XCTAssertTrue(gate.shouldPostpone(resume: {}))
        let abort = NSSelectorFromString("updater:didAbortWithError:")
        guard updater.responds(to: abort) else { return XCTFail("not implemented") }
        updater.perform(abort, with: NSObject(), with: NSError(domain: "SUSparkleErrorDomain", code: 4005))
        XCTAssertFalse(updater.isWaitingToInstall)
    }

    func testWaitingBannerWording() {
        XCTAssertEqual(SidebarView.updateWaitingText,
                       "Update ready. It installs when the current work is finished and open dialogs and file windows are closed.")
    }
}
