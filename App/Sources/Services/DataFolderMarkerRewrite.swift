import Darwin
import DuplicatorCore
import Foundation

/// A new owner marker, written beside the old one and not in force until `commit()`. `DataFolderOwnership.claim` never
/// replaces a marker; this is the one place that does, for a repair the user confirmed (`AppState.repairDataFolder(_:)`).
nonisolated struct DataFolderMarkerRewrite {
    private let staged: URL
    private let marker: URL

    /// Throws when the folder cannot be written, before anything has changed.
    init(folder: URL, bundleIdentifier: String) throws {
        marker = folder.appending(path: DataFolderOwnership.markerFileName, directoryHint: .notDirectory)
        staged = folder.appending(path: "\(DataFolderOwnership.markerFileName).\(UUID().uuidString)", directoryHint: .notDirectory)
        try Data(bundleIdentifier.utf8).write(to: staged, options: .withoutOverwriting)
    }

    /// Replaces the marker in one step: it holds the old identifier or the new one, never anything else.
    func commit() throws {
        guard rename(staged.path, marker.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: marker.path])
        }
    }

    /// Removes the staged marker unless it was committed.
    func discard() {
        unlink(staged.path)
    }
}
