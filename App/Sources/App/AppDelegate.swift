import AppKit

/// What AppKit asks of the app itself: starting the updates once it has launched, and whether a quit may go ahead.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Attached at launch, before the updater starts; without it every quit goes ahead.
    private(set) var gate: UpdateGate?
    private var preparedUpdates: (gate: UpdateGate, start: () -> Void)?

    /// The app hands these over while it is being built; the unit-test host hands over nothing.
    func prepareUpdates(gate: UpdateGate, start: @escaping () -> Void) {
        preparedUpdates = (gate, start)
    }

    /// Not tied to a window: a launch may restore none.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let updates = preparedUpdates else { return }
        preparedUpdates = nil
        gate = updates.gate  // before the updater can ask to quit
        updates.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        gate?.shouldCancelTermination() == true ? .terminateCancel : .terminateNow
    }
}
