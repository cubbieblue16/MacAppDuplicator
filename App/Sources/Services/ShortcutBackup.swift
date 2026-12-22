import DuplicatorCore
import Foundation

/// A copy of a shortcut from before its bundle is written again, so that the change can be undone when signing or a
/// later step fails. Writing the old settings again would need the same step that failed; putting the copy back does not.
nonisolated struct ShortcutBackup {
    let bundleURL: URL
    /// Where the changed bundle goes: another place than `bundleURL` when the bundle was renamed in Finder.
    let writtenURL: URL
    private let directory: URL
    /// Whether `writtenURL` is a second bundle that did not exist before, which undoing the change removes.
    private let removesWritten: Bool

    private var copy: URL { directory.appending(path: bundleURL.lastPathComponent, directoryHint: .isDirectory) }

    /// Copies the bundle to a temporary folder on the same volume; changes nothing else.
    init(of bundleURL: URL, writtenTo writtenURL: URL) throws {
        let fileManager = FileManager.default
        self.bundleURL = bundleURL
        self.writtenURL = writtenURL
        removesWritten = writtenURL.standardizedFileURL != bundleURL.standardizedFileURL && !fileManager.fileExists(atPath: writtenURL.path)
        directory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundleURL, create: true)
        do {
            try fileManager.copyItem(at: bundleURL, to: copy)
        } catch {
            discard()
            throw error
        }
    }

    /// Makes the disk as it was; touches nothing that is still the same.
    func restore() throws {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: bundleURL.path) {
            try fileManager.copyItem(at: copy, to: bundleURL)
        } else if !fileManager.contentsEqual(atPath: copy.path, andPath: bundleURL.path) {
            _ = try fileManager.replaceItemAt(bundleURL, withItemAt: copy, options: .usingNewMetadataOnly)
        }
        if removesWritten, fileManager.fileExists(atPath: writtenURL.path) {
            try fileManager.removeItem(at: writtenURL)
        }
    }

    /// What the user has to know after `restore()` failed with `error`, read from the bundles that are there now.
    func failedRestoreMessage(_ error: any Error) -> String {
        let places = removesWritten ? [bundleURL, writtenURL] : [bundleURL]
        let existing = places.filter { FileManager.default.fileExists(atPath: $0.path) }
        let states = existing.map { url -> String in
            guard let config = try? LibraryScanner.record(forBundleAt: url).config else {
                return "\(url.path) can no longer be read. Create that shortcut again."
            }
            return "Erase on quit is \(config.eraseOnQuit ? "still on" : "now off") in \(url.path). If the shortcut does not open, choose Regenerate."
        }
        let found = states.isEmpty ? "\(bundleURL.path) is no longer there. Create that shortcut again." : states.joined(separator: " ")
        return "The shortcut could not be put back as it was: \(error.localizedDescription) \(found)"
    }

    /// Removes the copy.
    func discard() {
        try? FileManager.default.removeItem(at: directory)
    }
}
