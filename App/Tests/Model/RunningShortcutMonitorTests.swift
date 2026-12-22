import AppKit
import Synchronization
import XCTest
@testable import DuplicatorCore
@testable import MacAppDuplicator

/// A process probe that returns canned results in call order and blocks gated calls until the test releases them.
final class GatedProbe: Sendable {
    private let results: [Set<String>]
    private let gates: [Int: DispatchSemaphore]
    private let callCount = Mutex(0)
    private let started = Mutex<Set<Int>>([])

    init(results: [Set<String>], gatedCalls: Set<Int>) {
        self.results = results
        self.gates = Dictionary(uniqueKeysWithValues: gatedCalls.map { ($0, DispatchSemaphore(value: 0)) })
    }

    /// Runs on the detached probe task, never on the main actor, so blocking on a gate is safe.
    func next() -> Set<String> {
        let call = callCount.withLock { count in
            count += 1
            return count
        }
        started.withLock { _ = $0.insert(call) }
        gates[call]?.wait()
        return results[min(call, results.count) - 1]
    }

    func hasStarted(call: Int) -> Bool { started.withLock { $0.contains(call) } }

    func release(call: Int) { gates[call]?.signal() }
}

final class RunningShortcutMonitorTests: XCTestCase {
    @MainActor
    func testStaleRefreshThatLandsLastIsDropped() async {
        let probe = GatedProbe(results: [["/stale/Old.app"], ["/fresh/New.app"]], gatedCalls: [1])
        let monitor = RunningShortcutMonitor(probe: { probe.next() })

        let stale = Task { await monitor.refresh() }
        await waitUntil { probe.hasStarted(call: 1) }
        await monitor.refresh()
        XCTAssertEqual(monitor.runningBundlePaths, ["/fresh/New.app"])

        probe.release(call: 1)
        await stale.value
        XCTAssertEqual(monitor.runningBundlePaths, ["/fresh/New.app"], "a stale refresh replaced a newer one")
        XCTAssertFalse(monitor.isRunning(bundleURL: URL(fileURLWithPath: "/stale/Old.app")))
    }

    @MainActor
    func testRunningIdentifiersComeFromTheInjectedProbeAndMatchCaseInsensitively() async {
        let monitor = RunningShortcutMonitor(probe: { [] }, identifierProbe: { ["com.mikekuta.appduplicator.chat-work"] })
        await monitor.refresh()

        XCTAssertTrue(monitor.isRunning(bundleURL: URL(fileURLWithPath: "/x/Chat Work.app"), bundleIdentifier: "com.mikekuta.AppDuplicator.Chat-Work"))
        XCTAssertFalse(monitor.isRunning(bundleURL: URL(fileURLWithPath: "/x/Other.app"), bundleIdentifier: "com.mikekuta.appduplicator.other"))
        XCTAssertFalse(monitor.isRunning(bundleURL: URL(fileURLWithPath: "/x/Chat Work.app")), "without an identifier only the path probe counts")
    }

    /// The live lookup, on a process this test starts from a bundle that it then renames.
    @MainActor
    func testAProcessIsFoundInItsBundleAfterARename() throws {
        let dir = try makeAppTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appending(path: "Helper.app", directoryHint: .isDirectory)
        let macOS = bundle.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/cat"), to: macOS.appending(path: "Helper"))
        // macOS stops a copy of a system program that keeps Apple's signature.
        try Signer().sign(bundle: macOS.appending(path: "Helper"), identity: nil)
        let process = Process()
        process.executableURL = macOS.appending(path: "Helper")
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        // macOS kills a process whose bundle moves while it starts, so wait until it answers.
        try input.fileHandleForWriting.write(contentsOf: Data("ready\n".utf8))
        XCTAssertEqual(output.fileHandleForReading.availableData, Data("ready\n".utf8))
        let renamed = dir.appending(path: "Renamed.app", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: bundle, to: renamed)

        let monitor = RunningShortcutMonitor(probe: { [] }, identifierProbe: { [] }, applicationProbe: { _ in false })
        XCTAssertEqual(monitor.liveState(bundleURL: renamed, bundleIdentifier: "x"), .running)
        XCTAssertEqual(monitor.liveState(bundleURL: dir.appending(path: "Rename.app"), bundleIdentifier: "x"), .notRunning)
    }

    /// The live lookup by bundle identifier, on the only application the test may rely on: its own host.
    @MainActor
    func testTheHostApplicationIsFoundByItsIdentifierInAnyCase() throws {
        let host = try XCTUnwrap(NSRunningApplication.current.bundleIdentifier)
        let monitor = RunningShortcutMonitor(probe: { [] }, identifierProbe: { [] }, executableProbe: { [] })
        let bundle = URL(fileURLWithPath: "/x/Host.app")
        XCTAssertEqual(monitor.liveState(bundleURL: bundle, bundleIdentifier: host), .running)
        XCTAssertEqual(monitor.liveState(bundleURL: bundle, bundleIdentifier: host.uppercased()), .running)
        XCTAssertEqual(monitor.liveState(bundleURL: bundle, bundleIdentifier: host + ".none"), .notRunning)
    }

    @MainActor
    func testLibraryUsesIdentifiersOnlyForWebApps() async throws {
        let (defaults, suite) = makeTestDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let web = makeWebConfig(name: "Chat Work")
        let monitor = RunningShortcutMonitor(probe: { [] }, identifierProbe: { [web.bundleIdentifier.lowercased()] })
        let library = ShortcutLibrary(settings: AppSettings(defaults: defaults, defaultSigningIdentity: "Ad-hoc"), monitor: monitor)
        await monitor.refresh()

        func record(_ config: ShortcutConfig) -> ShortcutRecord {
            ShortcutRecord(bundleURL: URL(fileURLWithPath: "/x/\(config.name).app"), config: config, engineVersion: ShortcutConfig.currentEngineVersion,
                           iconURL: nil, targetVersion: nil, targetExists: true, modifiedDate: .distantPast, provenance: .own)
        }
        var native = makeConfig(name: "Native Work")
        native.bundleIdentifier = web.bundleIdentifier
        XCTAssertTrue(library.isRunning(record(web)))
        XCTAssertFalse(library.isRunning(record(native)), "a native shortcut is only running when its launcher marker says so")
    }
}
