import Observation

/// Counts the operations that must not be cut off by the app quitting. An update waits for the count to reach zero.
@MainActor @Observable
final class WorkTracker {
    private(set) var activeCount = 0

    var isBusy: Bool { activeCount > 0 }

    /// Called when the last operation ends. A nested or overlapping operation does not call it on its own.
    @ObservationIgnored var onIdle: (() -> Void)?

    func run<T>(_ operation: () async throws -> T) async rethrows -> T {
        activeCount += 1
        defer {
            activeCount -= 1
            if activeCount == 0 { onIdle?() }
        }
        return try await operation()
    }
}
