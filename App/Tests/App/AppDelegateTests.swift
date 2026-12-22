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

    private func makeGate() -> UpdateGate {
        UpdateGate(hasActiveWork: { [unowned self] in busy }, hasOpenSheet: { false }, terminate: {})
    }

    func testWithoutAGateTheAppQuits() {
        XCTAssertEqual(reply(AppDelegate()), .terminateNow)
    }

    func testAnOrdinaryQuitDuringWorkIsNotCancelled() {
        let delegate = AppDelegate()
        delegate.gate = makeGate()
        busy = true
        XCTAssertEqual(reply(delegate), .terminateNow)
    }

    func testTheUpdatersQuitIsCancelledOnlyWhileWorkRuns() {
        let delegate = AppDelegate()
        let gate = makeGate()
        delegate.gate = gate
        gate.updaterWillRelaunch()
        busy = true
        XCTAssertEqual(reply(delegate), .terminateCancel)
        busy = false
        XCTAssertEqual(reply(delegate), .terminateNow)
    }
}
