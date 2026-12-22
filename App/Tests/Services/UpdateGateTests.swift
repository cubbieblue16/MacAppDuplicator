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
}
