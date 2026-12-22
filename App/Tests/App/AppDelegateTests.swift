import AppKit
import XCTest
@testable import MacAppDuplicator

/// The one thing the app delegate does: hold the updater's quit while work runs. An ordinary Quit goes through.
@MainActor
final class AppDelegateTests: XCTestCase {
    private var busy = false

    private func reply(_ delegate: AppDelegate) -> NSApplication.TerminateReply {
        delegate.applicationShouldTerminate(NSApplication.shared)
    }

    private func delegate(with gate: UpdateGate) -> AppDelegate {
        let delegate = AppDelegate()
        delegate.prepareUpdates(gate: gate, start: {})
        launch(delegate)
        return delegate
    }

    private func makeGate() -> UpdateGate {
        UpdateGate(hasActiveWork: { [unowned self] in busy }, hasOpenSheet: { false }, hasModalWindow: { false },
                   terminate: {})
    }

    func testWithoutAGateTheAppQuits() {
        XCTAssertEqual(reply(AppDelegate()), .terminateNow)
    }

    func testAnOrdinaryQuitDuringWorkIsNotCancelled() {
        let delegate = delegate(with: makeGate())
        busy = true
        XCTAssertEqual(reply(delegate), .terminateNow)
    }

    // MARK: - Launch

    private func launch(_ delegate: AppDelegate) {
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    }

    func testLaunchingAttachesTheGateAndStartsTheUpdaterOnce() {
        let delegate = AppDelegate()
        let gate = makeGate()
        var starts = 0
        delegate.prepareUpdates(gate: gate) {
            XCTAssertTrue(delegate.gate === gate, "attached before the updater can ask to quit")
            starts += 1
        }
        XCTAssertEqual(starts, 0, "not before the app has launched")
        launch(delegate)
        XCTAssertTrue(delegate.gate === gate)
        XCTAssertEqual(starts, 1)
        launch(delegate)
        XCTAssertEqual(starts, 1)
    }

    /// The unit-test host prepares nothing.
    func testLaunchingWithNothingPreparedAttachesNothing() {
        let delegate = AppDelegate()
        launch(delegate)
        XCTAssertNil(delegate.gate)
    }

    // MARK: - The gate as the app builds it (`UpdateGate.forApp`), on a real `WorkTracker` and `AppDelegate`

    private final class Windows: UpdateWindows {
        var windows: [NSWindow] = []
        var modalWindow: NSWindow?
    }

    /// A window that says it has a sheet, so none has to be shown.
    private final class SheetWindow: NSWindow {
        var stubSheet: NSWindow?
        override var attachedSheet: NSWindow? { stubSheet }
    }

    private func window() -> SheetWindow {
        let window = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                                 backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private func appGate(_ work: WorkTracker, _ windows: Windows, _ center: NotificationCenter,
                         _ delegate: AppDelegate) -> UpdateGate {
        let gate = UpdateGate.forApp(watching: work, application: { windows }, sheetsEndingIn: center, terminate: {})
        delegate.prepareUpdates(gate: gate, start: {})
        launch(delegate)
        return gate
    }

    func testTheAppsDelegateHoldsTheUpdatersQuitWhileTrackedWorkRuns() async {
        let work = WorkTracker()
        let delegate = AppDelegate()
        let gate = appGate(work, Windows(), NotificationCenter(), delegate)
        gate.updaterWillRelaunch()
        await work.run {
            XCTAssertEqual(reply(delegate), .terminateCancel)
        }
        XCTAssertEqual(reply(delegate), .terminateNow)
    }

    func testTheAppsGateSeesASheetOnAnyWindow() {
        let windows = Windows()
        let sheeted = window()
        windows.windows = [window(), sheeted]
        let gate = appGate(WorkTracker(), windows, NotificationCenter(), AppDelegate())
        XCTAssertFalse(gate.shouldPostpone(resume: {}))
        sheeted.stubSheet = window()
        XCTAssertTrue(gate.shouldPostpone(resume: {}))
    }

    func testTheAppsGateSeesAModalWindow() {
        let windows = Windows()
        windows.modalWindow = window()
        let gate = appGate(WorkTracker(), windows, NotificationCenter(), AppDelegate())
        XCTAssertTrue(gate.shouldPostpone(resume: {}))
    }

    func testTheAppsGateInstallsWhenTheWorkEnds() async {
        let work = WorkTracker()
        let gate = appGate(work, Windows(), NotificationCenter(), AppDelegate())
        var installs = 0
        await work.run {
            XCTAssertTrue(gate.shouldPostpone(resume: { installs += 1 }))
        }
        await waitUntil { installs == 1 }
        XCTAssertEqual(installs, 1)
    }

    func testTheAppsGateInstallsWhenASheetEnds() async {
        let windows = Windows()
        let sheeted = window()
        sheeted.stubSheet = window()
        windows.windows = [sheeted]
        let center = NotificationCenter()
        let gate = appGate(WorkTracker(), windows, center, AppDelegate())
        var installs = 0
        XCTAssertTrue(gate.shouldPostpone(resume: { installs += 1 }))
        sheeted.stubSheet = nil
        center.post(name: NSWindow.didEndSheetNotification, object: nil)
        await waitUntil { installs == 1 }
        XCTAssertEqual(installs, 1)
    }

    func testTheUpdatersQuitIsCancelledOnlyWhileWorkRuns() {
        let gate = makeGate()
        let delegate = delegate(with: gate)
        gate.updaterWillRelaunch()
        busy = true
        XCTAssertEqual(reply(delegate), .terminateCancel)
        busy = false
        XCTAssertEqual(reply(delegate), .terminateNow)
    }
}
