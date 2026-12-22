import XCTest
@testable import MacAppDuplicator

@MainActor
final class WorkTrackerTests: XCTestCase {
    private var tracker = WorkTracker()
    private var idleReports = 0

    override func setUp() async throws {
        tracker = WorkTracker()
        idleReports = 0
        tracker.onIdle = { [unowned self] in idleReports += 1 }
    }

    func testStartsIdleAndReportsNothing() {
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(tracker.activeCount, 0)
        XCTAssertEqual(idleReports, 0)
    }

    func testRunIsBusyWhileTheOperationRunsAndReturnsItsValue() async {
        let value = await tracker.run {
            XCTAssertTrue(tracker.isBusy)
            XCTAssertEqual(tracker.activeCount, 1)
            await Task.yield()
            return 7
        }
        XCTAssertEqual(value, 7)
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(idleReports, 1)
    }

    func testNestedWorkStaysBusyUntilTheOuterOneEndsAndReportsIdleOnce() async {
        await tracker.run {
            await tracker.run {
                XCTAssertEqual(tracker.activeCount, 2)
            }
            XCTAssertTrue(tracker.isBusy)
            XCTAssertEqual(tracker.activeCount, 1)
            XCTAssertEqual(idleReports, 0)
        }
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(idleReports, 1)
    }

    func testOverlappingWorkReportsIdleOnceWhenTheLastOneEnds() async {
        let first = AsyncStream<Void>.makeStream()
        let second = AsyncStream<Void>.makeStream()
        let tracker = tracker
        let firstTask = Task { await tracker.run { for await _ in first.stream {} } }
        let secondTask = Task { await tracker.run { for await _ in second.stream {} } }
        await waitUntil { tracker.activeCount == 2 }
        XCTAssertEqual(tracker.activeCount, 2)

        first.continuation.finish()
        await firstTask.value
        XCTAssertTrue(tracker.isBusy)
        XCTAssertEqual(idleReports, 0)

        second.continuation.finish()
        await secondTask.value
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(idleReports, 1)
    }

    func testAThrowingOperationStillEndsItsCount() async {
        struct Failure: Error {}
        do {
            try await tracker.run { throw Failure() }
            XCTFail("expected the operation's error")
        } catch {
            XCTAssertTrue(error is Failure)
        }
        XCTAssertFalse(tracker.isBusy)
        XCTAssertEqual(idleReports, 1)
    }

    func testIdleIsReportedAgainForLaterWork() async {
        await tracker.run {}
        await tracker.run {}
        XCTAssertEqual(idleReports, 2)
    }
}
