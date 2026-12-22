import XCTest
@testable import DuplicatorCore
@testable import MacAppDuplicator

/// Reports how much work `AppState` is tracking while it removes web data.
private final class ObservingWebDataRemover: WebDataRemoving, Sendable {
    let observe: @MainActor @Sendable () -> Void

    init(observe: @escaping @MainActor @Sendable () -> Void) {
        self.observe = observe
    }

    func removeWebData(identifier: UUID, bundleIdentifier: String) async throws {
        await observe()
    }
}

/// The five operations an update must not cut off are counted in `AppState.work`.
@MainActor
final class AppStateWorkTests: XCTestCase {
    private var dir: URL!
    private var out: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var settings: AppSettings!
    private var library: ShortcutLibrary!
    private var state: AppState!
    private var countsDuringRemoval: [Int] = []
    private var idleReports = 0

    override func setUp() async throws {
        dir = try makeAppTemporaryDirectory()
        out = dir.appending(path: "out", directoryHint: .isDirectory)
        (defaults, suite) = makeTestDefaults()
        settings = AppSettings(defaults: defaults, defaultSigningIdentity: AppSettings.adHocIdentityName)
        settings.outputFolder = out
        library = ShortcutLibrary(settings: settings, monitor: RunningShortcutMonitor(probe: { [] }, identifierProbe: { [] }))
        let launcher = dir.appending(path: "Launcher")
        let webShell = dir.appending(path: "WebShell")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: launcher)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: webShell)
        countsDuringRemoval = []
        idleReports = 0
        state = makeWebTestAppState(
            settings: settings, library: library, launcher: launcher, webShell: webShell,
            remover: ObservingWebDataRemover { [unowned self] in countsDuringRemoval.append(state.work.activeCount) })
        state.work.onIdle = { [unowned self] in idleReports += 1 }
    }

    override func tearDown() async throws {
        library.stop()
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: dir)
    }

    private func makeWebRecord() async throws -> ShortcutRecord {
        let bundle = try writeShortcutBundle(
            named: "Chat", in: out, config: makeWebShortcutConfig(name: "Chat"),
            extraInfo: [ShortcutConfig.installTokenInfoPlistKey: settings.installToken])
        try adHocSignFixture(bundle)
        await library.rescan()
        return try XCTUnwrap(library.record(for: bundle))
    }

    func testRemoveWebDataIsTracked() async throws {
        let record = try await makeWebRecord()

        let removed = await state.removeWebData(for: record)

        XCTAssertTrue(removed)
        XCTAssertEqual(countsDuringRemoval, [1])
        XCTAssertEqual(state.work.activeCount, 0)
        XCTAssertEqual(idleReports, 1)
    }

    func testDeleteWithWebDataCountsBothOperationsAndReportsIdleOnce() async throws {
        let record = try await makeWebRecord()

        let trashed = await state.delete(record, removeData: false, removeWebData: true)

        XCTAssertEqual(countsDuringRemoval, [2], "delete calls removeWebData, so the two nest")
        XCTAssertEqual(state.work.activeCount, 0)
        XCTAssertEqual(idleReports, 1)
        for url in trashed { try FileManager.default.removeItem(at: url) }
    }

    func testRebuildTrustAndExportAreTracked() async throws {
        _ = await state.rebuildAll()
        XCTAssertEqual(idleReports, 1)

        _ = await state.trustLegacyShortcuts(LegacyTrustReview(approvals: []))
        XCTAssertEqual(idleReports, 2)

        let record = try await makeWebRecord()
        _ = await state.exportCopy(record, to: dir.appending(path: "Exported.app", directoryHint: .isDirectory))
        XCTAssertEqual(idleReports, 3)
        XCTAssertEqual(state.work.activeCount, 0)
    }
}
