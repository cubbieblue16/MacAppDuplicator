import AppKit
import Observation

/// Decides when an update may quit the app (design 2026-12-22-self-update, 5.3). It knows nothing of Sparkle: the
/// updater passes in the block that installs, and the app says whether work is running or a sheet is open.
@MainActor @Observable
final class UpdateGate {
    @ObservationIgnored private let hasActiveWork: () -> Bool
    @ObservationIgnored private let hasOpenSheet: () -> Bool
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

    init(hasActiveWork: @escaping () -> Bool, hasOpenSheet: @escaping () -> Bool, terminate: @escaping () -> Void) {
        self.hasActiveWork = hasActiveWork
        self.hasOpenSheet = hasOpenSheet
        self.terminate = terminate
    }

    /// Sparkle asks this once per update. True keeps `resume`, to be called when the app is next idle.
    func shouldPostpone(resume: @escaping () -> Void) -> Bool {
        guard hasActiveWork() || hasOpenSheet() else { return false }
        heldInstall = resume
        return true
    }

    func updaterWillRelaunch() {
        isUpdaterQuitting = true
    }

    /// True only for the updater's quit during tracked work; the user's own Quit is never touched.
    func shouldCancelTermination() -> Bool {
        isUpdaterQuitting && hasActiveWork()
    }

    /// Called whenever an operation ends or a sheet closes.
    func becameIdle() {
        guard !hasActiveWork(), !hasOpenSheet() else { return }
        if let install = heldInstall {
            heldInstall = nil
            install()
        } else if isUpdaterQuitting {
            terminate()
        }
    }
}
