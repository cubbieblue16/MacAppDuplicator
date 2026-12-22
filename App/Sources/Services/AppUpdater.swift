import Combine
import Observation
import Sparkle

/// Owns Sparkle's standard updater (self-update design §4.3). Sparkle shows its own windows and errors, and stores the
/// automatic-check setting itself; the app keeps no second copy of it.
@MainActor @Observable
final class AppUpdater: NSObject {
    /// False while a check is in progress, before `start()`, and always when disabled.
    private(set) var canCheckForUpdates = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var subscription: AnyCancellable?

    init(isEnabled: Bool) {
        super.init()
        // The unit-test host must not create any Sparkle object: Sparkle writes to the real standard defaults.
        guard isEnabled else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        // Sparkle publishes this on the main thread.
        subscription = controller.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
            MainActor.assumeIsolated { self?.canCheckForUpdates = value }
        }
    }

    /// Starts Sparkle. With automatic checking off this makes no request. Calling it again does nothing.
    func start() { controller?.startUpdater() }

    /// A check the user asked for: Sparkle reports the result, errors included.
    func checkForUpdates() { controller?.checkForUpdates(nil) }

    /// Whether Sparkle looks for an update once a day; off unless the user turns it on. Not observable: read it when a
    /// view appears. An unchanged value is not written back, so showing the switch stores nothing.
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != newValue else { return }
            updater.automaticallyChecksForUpdates = newValue
        }
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// No system profile is sent with a check (design D2).
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }
}
