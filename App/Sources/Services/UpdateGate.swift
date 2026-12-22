import AppKit
import Observation

/// The windows the gate looks at.
@MainActor
protocol UpdateWindows {
    var windows: [NSWindow] { get }
    var modalWindow: NSWindow? { get }
}

extension NSApplication: UpdateWindows {}

/// Decides when an update may quit the app (design 2026-12-22-self-update, 5.3). It knows nothing of Sparkle: the
/// updater passes in the block that installs, and the app says whether work is running, a sheet is open or a window is
/// modal.
@MainActor @Observable
final class UpdateGate {
    @ObservationIgnored private let hasActiveWork: () -> Bool
    @ObservationIgnored private let hasOpenSheet: () -> Bool
    @ObservationIgnored private let hasModalWindow: () -> Bool
    @ObservationIgnored private let terminate: () -> Void
    /// The install block Sparkle handed over while the app was busy. Cleared before it is called.
    private var heldInstall: (() -> Void)?
    /// Set once the updater is about to quit the app, so that quit can be told from the user's own.
    @ObservationIgnored private var isUpdaterQuitting = false
    @ObservationIgnored private var sheetObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var pendingCheck: Task<Void, Never>?

    /// How long the app must stay idle before the gate acts on it. The operation that just ended has not shown its
    /// result yet, and a sheet that opens as another one closes attaches a few tens of milliseconds later.
    private static let settleTime = Duration.milliseconds(500)

    var isWaitingToInstall: Bool { heldInstall != nil }

    init(hasActiveWork: @escaping () -> Bool, hasOpenSheet: @escaping () -> Bool,
         hasModalWindow: @escaping () -> Bool, terminate: @escaping () -> Void) {
        self.hasActiveWork = hasActiveWork
        self.hasOpenSheet = hasOpenSheet
        self.hasModalWindow = hasModalWindow
        self.terminate = terminate
    }

    /// The gate as the app runs it: it reads the real work and windows, and hears when either may have let go.
    /// `application` is read at each check, not now: `NSApp` does not exist yet when the app builds the gate.
    static func forApp(watching work: WorkTracker,
                       application: @escaping () -> any UpdateWindows = { NSApp },
                       sheetsEndingIn center: NotificationCenter = .default,
                       terminate: @escaping () -> Void = { NSApp.terminate(nil) }) -> UpdateGate {
        let gate = UpdateGate(
            hasActiveWork: { work.isBusy },
            hasOpenSheet: { application().windows.contains { $0.attachedSheet != nil } },
            hasModalWindow: { application().modalWindow != nil },
            terminate: terminate)
        gate.watch(work, sheetsEndingIn: center)
        return gate
    }

    /// Reports to the gate when the tracked work ends and when a sheet closes.
    func watch(_ work: WorkTracker, sheetsEndingIn center: NotificationCenter) {
        work.onIdle = { [weak self] in self?.checkAfterSettling() }
        guard sheetObserver == nil else { return }
        sheetObserver = center.addObserver(
            forName: NSWindow.didEndSheetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAfterSettling() }
        }
    }

    private func checkAfterSettling() {
        pendingCheck?.cancel()
        pendingCheck = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.settleTime)
            } catch {
                return  // A later event restarted the wait.
            }
            self?.becameIdle()
        }
    }

    /// No notification says a file panel closed, so while one is up and an install or a quit is pending, the gate
    /// looks again after the next pause.
    private func checkAgainWhileModal() {
        guard heldInstall != nil || isUpdaterQuitting, hasModalWindow() else { return }
        checkAfterSettling()
    }

    /// Sparkle asks this once per update. True keeps `resume`, to be called when the app is next idle.
    func shouldPostpone(resume: @escaping () -> Void) -> Bool {
        guard hasActiveWork() || hasOpenSheet() || hasModalWindow() else { return false }
        heldInstall = resume
        checkAgainWhileModal()
        return true
    }

    /// AppKit drops a quit that arrives during a modal session without asking the delegate, and a panel can open
    /// before that quit gets here. So the gate always looks after the next pause: if the app is still there and idle,
    /// it repeats the quit.
    func updaterWillRelaunch() {
        isUpdaterQuitting = true
        checkAfterSettling()
    }

    /// The update ended on an error: no quit of the updater's is coming, and the block it handed over is dead.
    func updaterDidAbort() {
        heldInstall = nil
        isUpdaterQuitting = false
        pendingCheck?.cancel()
    }

    /// True only for the updater's quit during tracked work; the user's own Quit is never touched.
    func shouldCancelTermination() -> Bool {
        isUpdaterQuitting && hasActiveWork()
    }

    /// Called whenever an operation ends or a sheet closes, and again while a modal window is in the way.
    func becameIdle() {
        checkAgainWhileModal()
        guard !hasActiveWork(), !hasOpenSheet(), !hasModalWindow() else { return }
        if let install = heldInstall {
            heldInstall = nil
            install()
        } else if isUpdaterQuitting {
            terminate()
        }
    }
}
