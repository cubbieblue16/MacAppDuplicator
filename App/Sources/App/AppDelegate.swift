import AppKit

/// The one decision AppKit asks of the app itself: whether a quit may go ahead.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Handed over before the updater starts; without it every quit goes ahead.
    var gate: UpdateGate?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        gate?.shouldCancelTermination() == true ? .terminateCancel : .terminateNow
    }
}
