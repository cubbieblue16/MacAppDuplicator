import AppKit
import DuplicatorCore
import Observation

/// Which shortcut bundles currently have a live process. After `execve` the target checks in under its own bundle,
/// so NSRunningApplication cannot tell shortcuts apart; the launcher's `MAD_SHORTCUT_BUNDLE` env entry can (spec §7).
@MainActor
@Observable
final class RunningShortcutMonitor {
    /// Standardized paths of shortcut bundles with at least one running process.
    private(set) var runningBundlePaths: Set<String> = []
    /// Lower-cased bundle identifiers of the running applications; web apps are matched through these.
    private(set) var runningBundleIdentifiers: Set<String> = []

    private var observers: [NSObjectProtocol] = []
    private var refreshTask: Task<Void, Never>?
    private let probe: @Sendable () -> Set<String>
    /// Reads the running applications' bundle identifiers on the main actor (`NSWorkspace`); nil means the live list.
    private let identifierProbe: (@MainActor () -> Set<String>)?
    /// Whether an application with a bundle identifier is running now; nil means the live answer.
    private let applicationProbe: (@MainActor (String) -> Bool)?
    /// Lists the executable path of every live process.
    private let executableProbe: @Sendable () -> [String]
    /// Bumped by every `refresh()`; only the newest refresh may publish its paths (final review M7).
    @ObservationIgnored private var refreshGeneration: UInt64 = 0

    /// `probe` lists the standardized bundle paths of running shortcuts; it runs detached, off the main actor.
    /// Tests inject a stub. The default is a nonisolated closure, never a main-actor value.
    init(
        probe: @escaping @Sendable () -> Set<String> = { RunningShortcutMonitor.liveRunningBundlePaths() },
        identifierProbe: (@MainActor () -> Set<String>)? = nil,
        applicationProbe: (@MainActor (String) -> Bool)? = nil,
        executableProbe: @escaping @Sendable () -> [String] = { RunningShortcutMonitor.liveExecutablePaths() }
    ) {
        self.probe = probe
        self.identifierProbe = identifierProbe
        self.applicationProbe = applicationProbe
        self.executableProbe = executableProbe
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            })
        }
        scheduleRefresh()
    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Rescans process environments once. Safe to call while a scheduled refresh is pending: overlapping refreshes
    /// can finish out of order, so only the newest one publishes its paths (final review M7).
    func refresh() async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let probe = probe
        let paths = await Task.detached(priority: .utility) { probe() }.value
        guard generation == refreshGeneration else { return }
        runningBundlePaths = paths
        runningBundleIdentifiers = identifierProbe?() ?? Self.liveRunningBundleIdentifiers()
    }

    /// What a look at the processes says about one shortcut.
    enum LiveState: Equatable {
        case notRunning
        case running
        /// A shortcut started from this path is running, and no readable shortcut is there now to say which one it is.
        case unidentified(path: String)
    }

    /// Looks for any process of the shortcut now, on the caller's thread, and publishes nothing. The helper that erases
    /// after a quit is found by whatever its launch mode leaves to see: a System Launch helper is an application with the
    /// shortcut's identifier and no `MAD_SHORTCUT_BUNDLE`; a Dock helper has that variable, holding the path the bundle
    /// had at launch, and may not be an application at all. The kernel's executable path follows a bundle that is
    /// renamed, and a copy of the bundle has the same identifier.
    func liveState(bundleURL: URL, bundleIdentifier: String) -> LiveState {
        let started = probe()
        if started.contains(bundleURL.standardizedFileURL.path) { return .running }
        if applicationProbe?(bundleIdentifier) ?? Self.isApplicationRunning(bundleIdentifier) { return .running }
        let bundle = CanonicalPath(bundleURL.path)
        if executableProbe().contains(where: { CanonicalPath($0).isInside(bundle) }) { return .running }

        var unidentified: String?
        for path in started.sorted() {
            guard let found = try? LibraryScanner.record(forBundleAt: URL(fileURLWithPath: path, isDirectory: true)).config.bundleIdentifier else {
                unidentified = unidentified ?? path
                continue
            }
            if found.caseInsensitiveCompare(bundleIdentifier) == .orderedSame { return .running }
        }
        return unidentified.map { .unidentified(path: $0) } ?? .notRunning
    }

    /// Asks Launch Services as well as `NSWorkspace`, whose list changes only while the main run loop runs.
    private static func isApplicationRunning(_ bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
            || liveRunningBundleIdentifiers().contains(bundleIdentifier.lowercased())
    }

    nonisolated static func liveExecutablePaths() -> [String] {
        ProcessEnvironment.allProcessIDs().compactMap { ProcessWatcher.executablePath(of: $0) }
    }

    /// Standardized paths from every process's `MAD_SHORTCUT_BUNDLE` entry (spec §7). Nonisolated because it runs
    /// detached; the body is the expression `refresh()` ran inline before the seam existed.
    nonisolated static func liveRunningBundlePaths() -> Set<String> {
        let key = DataSeparationPlanner.shortcutBundleKey
        return Set(ProcessEnvironment.values(forEnvironmentKey: key).values.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    }

    func isRunning(bundleURL: URL) -> Bool {
        runningBundlePaths.contains(bundleURL.standardizedFileURL.path)
    }

    /// A web app is the web shell itself, so it shows up in `NSWorkspace` under its own bundle identifier.
    func isRunning(bundleURL: URL, bundleIdentifier: String?) -> Bool {
        if isRunning(bundleURL: bundleURL) { return true }
        guard let bundleIdentifier else { return false }
        return runningBundleIdentifiers.contains(bundleIdentifier.lowercased())
    }

    /// Lower-cased bundle identifiers of the running applications.
    static func liveRunningBundleIdentifiers() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            // LaunchServices check-in happens up to ~1 s after exec; wait so a fresh launch is seen with its final env.
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            await self?.refresh()
        }
    }
}
