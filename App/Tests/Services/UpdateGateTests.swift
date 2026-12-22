import AppKit
import Observation
import XCTest
@testable import MacAppDuplicator

/// The gate's decisions (spec 5.3), with the app's answers (work, sheets, terminate) stood in for by properties.
@MainActor
final class UpdateGateTests: XCTestCase {
    private var busy = false
    private var sheet = false
    private var installs = 0
    private var terminations = 0
    private var gate: UpdateGate!

    override func setUp() async throws {
        busy = false
        sheet = false
        installs = 0
        terminations = 0
        gate = UpdateGate(
            hasActiveWork: { [unowned self] in busy },
            hasOpenSheet: { [unowned self] in sheet },
            terminate: { [unowned self] in terminations += 1 })
    }

    /// Sparkle's install block, asked about once per update.
    private func askToRelaunch() -> Bool {
        gate.shouldPostpone(resume: { [unowned self] in installs += 1 })
    }

    func testIdleMeansNoDelayAndNothingIsKept() {
        XCTAssertFalse(askToRelaunch())
        XCTAssertFalse(gate.isWaitingToInstall)
        gate.becameIdle()
        XCTAssertEqual(installs, 0)
        XCTAssertEqual(terminations, 0)
    }

    func testBusyKeepsTheBlockAndCallsItExactlyOnce() {
        busy = true
        XCTAssertTrue(askToRelaunch())
        XCTAssertTrue(gate.isWaitingToInstall)

        gate.becameIdle()
        XCTAssertEqual(installs, 0, "work is still running")

        busy = false
        gate.becameIdle()
        XCTAssertEqual(installs, 1)
        XCTAssertFalse(gate.isWaitingToInstall)

        gate.becameIdle()
        XCTAssertEqual(installs, 1, "the block is called once")
        XCTAssertEqual(terminations, 0)
    }

    func testAnOpenSheetCountsAsBusy() {
        sheet = true
        XCTAssertTrue(askToRelaunch())
        gate.becameIdle()
        XCTAssertEqual(installs, 0)
        sheet = false
        gate.becameIdle()
        XCTAssertEqual(installs, 1)
    }

    func testTheBlockWaitsForTheWorkAndTheSheet() {
        busy = true
        sheet = true
        XCTAssertTrue(askToRelaunch())
        busy = false
        gate.becameIdle()
        XCTAssertEqual(installs, 0, "a sheet is still open")
        busy = true
        sheet = false
        gate.becameIdle()
        XCTAssertEqual(installs, 0, "more work started")
        busy = false
        gate.becameIdle()
        XCTAssertEqual(installs, 1)
    }

    func testABlockThatReportsIdleAgainIsStillCalledOnce() {
        busy = true
        XCTAssertTrue(gate.shouldPostpone(resume: { [unowned self] in
            installs += 1
            guard installs == 1 else { return }
            gate.becameIdle()
        }))
        busy = false
        gate.becameIdle()
        XCTAssertEqual(installs, 1)
    }

    func testWaitingIsObservable() {
        let changed = expectation(description: "isWaitingToInstall changed")
        withObservationTracking {
            _ = gate.isWaitingToInstall
        } onChange: {
            changed.fulfill()
        }
        busy = true
        XCTAssertTrue(askToRelaunch())
        wait(for: [changed], timeout: 1)
    }

    func testWorkStartingAfterTheBlockRanCancelsTheUpdatersQuitAndRepeatsItWhenIdle() {
        busy = true
        XCTAssertTrue(askToRelaunch())
        busy = false
        gate.becameIdle()
        XCTAssertEqual(installs, 1)

        busy = true
        gate.updaterWillRelaunch()
        XCTAssertTrue(gate.shouldCancelTermination())
        gate.becameIdle()
        XCTAssertEqual(terminations, 0, "the work is still running")

        busy = false
        XCTAssertFalse(gate.shouldCancelTermination())
        gate.becameIdle()
        XCTAssertEqual(terminations, 1)
        XCTAssertEqual(installs, 1)
    }

    func testWorkStartingAfterAnImmediateGoAheadCancelsTheUpdatersQuit() {
        XCTAssertFalse(askToRelaunch())
        busy = true
        gate.updaterWillRelaunch()
        XCTAssertTrue(gate.shouldCancelTermination())
        busy = false
        gate.becameIdle()
        XCTAssertEqual(terminations, 1)
        XCTAssertEqual(installs, 0, "nothing was held")
    }

    func testASheetDoesNotCancelTheUpdatersQuitButDelaysRepeatingIt() {
        gate.updaterWillRelaunch()
        sheet = true
        XCTAssertFalse(gate.shouldCancelTermination(), "only tracked work cancels a quit")
        gate.becameIdle()
        XCTAssertEqual(terminations, 0)
        sheet = false
        gate.becameIdle()
        XCTAssertEqual(terminations, 1)
    }

    func testAnOrdinaryQuitIsNeverAffected() {
        XCTAssertFalse(gate.shouldCancelTermination())
        busy = true
        sheet = true
        XCTAssertFalse(gate.shouldCancelTermination())
        // An update waiting to install does not make the user's own Quit wait either.
        XCTAssertTrue(askToRelaunch())
        XCTAssertFalse(gate.shouldCancelTermination())
        busy = false
        sheet = false
        gate.becameIdle()
        XCTAssertEqual(terminations, 0, "the gate only repeats a quit the updater asked for")
    }

    // MARK: - Watching the app (`watch`)

    /// Longer than the pause the gate takes before it acts on an idle event.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(900))
    }

    private func watchingGate(_ work: WorkTracker, _ center: NotificationCenter) -> UpdateGate {
        let watching = UpdateGate(
            hasActiveWork: { work.isBusy },
            hasOpenSheet: { [unowned self] in sheet },
            terminate: { [unowned self] in terminations += 1 })
        watching.watch(work, sheetsEndingIn: center)
        return watching
    }

    func testWorkEndingInstallsAfterAPauseAndNotAtOnce() async {
        let work = WorkTracker()
        let watching = watchingGate(work, NotificationCenter())
        await work.run {
            XCTAssertTrue(watching.shouldPostpone(resume: { [unowned self] in installs += 1 }))
        }
        XCTAssertEqual(installs, 0, "the caller has not yet shown its result")
        await waitUntil { self.installs == 1 }
        XCTAssertEqual(installs, 1)
    }

    func testASheetOpenedByTheWorkThatEndedKeepsTheInstallWaitingUntilItCloses() async throws {
        let work = WorkTracker()
        let center = NotificationCenter()
        let watching = watchingGate(work, center)
        await work.run {
            XCTAssertTrue(watching.shouldPostpone(resume: { [unowned self] in installs += 1 }))
        }
        sheet = true
        try await settle()
        XCTAssertEqual(installs, 0)

        sheet = false
        center.post(name: NSWindow.didEndSheetNotification, object: nil)
        await waitUntil { self.installs == 1 }
        XCTAssertEqual(installs, 1)
    }

    func testASheetThatOpensAsAnotherEndsKeepsTheInstallWaiting() async throws {
        let work = WorkTracker()
        let center = NotificationCenter()
        let watching = watchingGate(work, center)
        sheet = true
        XCTAssertTrue(watching.shouldPostpone(resume: { [unowned self] in installs += 1 }))

        sheet = false
        center.post(name: NSWindow.didEndSheetNotification, object: nil)
        XCTAssertEqual(installs, 0, "not on the notification itself")
        sheet = true
        try await settle()
        XCTAssertEqual(installs, 0)
    }

    func testWatchingAgainDoesNotAddASecondObserver() async throws {
        let work = WorkTracker()
        let center = NotificationCenter()
        let watching = watchingGate(work, center)
        watching.watch(work, sheetsEndingIn: center)
        watching.updaterWillRelaunch()
        center.post(name: NSWindow.didEndSheetNotification, object: nil)
        try await settle()
        XCTAssertEqual(terminations, 1)
    }

    func testEachNewIdleEventRestartsThePause() async throws {
        let center = NotificationCenter()
        let watching = watchingGate(WorkTracker(), center)
        sheet = true
        XCTAssertTrue(watching.shouldPostpone(resume: { [unowned self] in installs += 1 }))
        sheet = false
        // Sheets that keep closing, each well inside the pause, for longer than the pause.
        for _ in 0..<9 {
            center.post(name: NSWindow.didEndSheetNotification, object: nil)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(installs, 0)
        }
        await waitUntil { self.installs == 1 }
        XCTAssertEqual(installs, 1)
    }
}
