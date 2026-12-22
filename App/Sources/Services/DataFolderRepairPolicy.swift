import DuplicatorCore
import Foundation

/// Repair…: when a data folder's owner marker names another shortcut, Erase on quit refuses the folder, and only the
/// user can say that the folder now belongs to this one. The marker decides whether everything in the folder may later
/// be erased, so a repair is possible only when every check here passes, and nothing calls this without the user.
///
/// What cannot be seen from here, and why the confirmation asks the user: a shortcut outside the library folders that
/// Launch Services does not know, for example in a subfolder of one or on a disk that is not connected; and a helper
/// that reads its settings at launch and whose bundle was moved and then replaced while it ran. Such a helper erases as
/// soon as the marker names its shortcut, so the confirmation says to quit the shortcut first.
nonisolated enum DataFolderRepairPolicy {
    /// A repair that passed every check, for the confirmation to name. `AppState.repairDataFolder(_:)` checks again.
    struct Repair: Equatable, Sendable {
        /// The shortcut as the check's own scan read it.
        let record: ShortcutRecord
        /// The data folder, symbolic links resolved.
        let folder: URL
        /// The bundle identifier in the folder's marker.
        let oldIdentifier: String
    }

    /// Why a folder is not repaired; the text is shown to the user.
    enum Refusal: Error, Equatable, LocalizedError {
        case incompleteScan([String])
        case notFound
        case notCreatedHere
        case running
        case unidentifiedRunning(path: String)
        case notNeeded
        case eraseRefused(String)
        case folderRefused(String)
        case notAShortcutIdentifier(String)
        case usedInLibrary(identifier: String, name: String)
        case installed(identifier: String, path: String)
        case mentioned(name: String)
        case changedSinceConfirmation

        var errorDescription: String? {
            switch self {
            case .incompleteScan(let problems):
                "App Duplicator could not check every shortcut, so another one may still use this folder. Fix or reconnect these, then try again: \(problems.joined(separator: "; "))"
            case .notFound: "The shortcut is no longer in your library folders."
            case .notCreatedHere: "Only an app shortcut created by this App Duplicator can be repaired."
            case .running: "The shortcut is running. Quit it, then try again."
            case .unidentifiedRunning(let path): "A shortcut that was started from \(path) is still running, and App Duplicator can no longer read it there, so it cannot tell whether it is this one. Quit that shortcut, then try again."
            case .notNeeded: "This shortcut's data folder does not need a repair."
            case .eraseRefused(let reason): "Erase on quit never empties this folder for a reason a repair cannot change: \(reason)."
            case .folderRefused(let reason): reason
            case .notAShortcutIdentifier(let found): "The folder is marked as belonging to “\(found)”, which is not an App Duplicator shortcut."
            case .usedInLibrary(let identifier, let name): "The folder is marked as belonging to \(identifier), and the shortcut “\(name)” has that identifier. It may still use this folder."
            case .installed(let identifier, let path): "The folder is marked as belonging to \(identifier), and the app at \(path) has that identifier. It may still use this folder."
            case .mentioned(let name): "The arguments, environment variables or other settings of the shortcut “\(name)” name this folder, so it may use it."
            case .changedSinceConfirmation: "The data folder or its owner changed after you were asked. Try again."
            }
        }
    }

    /// What `check` compares the shortcut with, apart from the scan.
    struct Context {
        let outputFolder: URL
        let libraryFolders: [URL]
        let home: URL
        /// Whether the shortcut has a live process now, its helper included.
        let liveState: (ShortcutRecord) -> RunningShortcutMonitor.LiveState
        /// Where Launch Services finds an app with a bundle identifier, or nil.
        let installedApp: (String) -> URL?
    }

    /// Whether the editor shows Repair… for `record`: an app shortcut created here whose saved data folder is refused
    /// by Erase on quit only because its marker names another shortcut. The full check runs when the user asks.
    static func isOffered(for record: ShortcutRecord, home: URL) -> Bool {
        guard isEligible(record), record.config.dataMode != .disabled, let path = record.config.effectiveDataPath(home: home) else { return false }
        return EraseOnQuitPolicy.check(dataPath: path, home: home, bundleIdentifier: record.config.bundleIdentifier) == .failure(.ownerMarkerMismatch)
    }

    /// The refusal the editor shows beside Repair…, or nil when it shows no button: `eraseMessage` when turning Erase on
    /// quit on was just refused, else the same text for a shortcut that already has it on. Nil too while the draft uses
    /// another folder than the saved shortcut, which is the one a repair changes.
    static func offerMessage(for record: ShortcutRecord, draft: ShortcutConfig, eraseMessage: String?, home: URL) -> String? {
        guard eraseMessage != nil || draft.eraseOnQuit, draft.dataMode != .disabled,
              draft.effectiveDataPath(home: home) == record.config.effectiveDataPath(home: home), isOffered(for: record, home: home) else { return nil }
        if let eraseMessage { return eraseMessage }
        guard case .refused(let message) = HelperEditorPolicy.eraseCheck(for: record.config, home: home) else { return nil }
        return message
    }

    /// Runs every check against `scan`, which must be the caller's own: `ShortcutLibrary.records` can be older than the
    /// disk. The first check that fails is the answer.
    static func check(bundleURL: URL, scan: ScanResult, context: Context) -> Result<Repair, Refusal> {
        let problems = scan.warnings + scan.skipped.map(\.path)
        guard problems.isEmpty else { return .failure(.incompleteScan(problems)) }

        let path = bundleURL.standardizedFileURL.path
        guard let record = scan.records.first(where: { $0.bundleURL.standardizedFileURL.path == path }) else { return .failure(.notFound) }
        guard isEligible(record) else { return .failure(.notCreatedHere) }
        let config = record.config
        guard config.dataMode != .disabled, let dataPath = config.effectiveDataPath(home: context.home) else { return .failure(.notNeeded) }
        if let refusal = refusal(for: context.liveState(record)) { return .failure(refusal) }

        // The mismatch is the last thing `EraseOnQuitPolicy` checks, so getting it means nothing else is wrong.
        switch EraseOnQuitPolicy.check(dataPath: dataPath, home: context.home, bundleIdentifier: config.bundleIdentifier) {
        case .success: return .failure(.notNeeded)
        case .failure(.ownerMarkerMismatch): break
        case .failure(let refusal): return .failure(.eraseRefused(refusal.logReason))
        }

        let folder: URL
        let guarded = DataPathGuard.validate(
            dataPath: dataPath, targetPath: config.targetPath, outputFolder: context.outputFolder, libraryFolders: context.libraryFolders,
            otherRecordDataPaths: dataPaths(of: scan.records, excluding: record.bundleURL, home: context.home), home: context.home,
            resolvedTargetPath: TargetResolver().resolvedPath(targetPath: config.targetPath, targetBundleIdentifier: config.targetBundleIdentifier),
            targetBundleIdentifier: config.targetBundleIdentifier, shortcutBundles: scan.records.map(\.bundleURL))
        switch guarded {
        case .success(let resolved): folder = resolved
        case .failure(let error): return .failure(.folderRefused(error.localizedDescription))
        }
        let mention = FolderMention(folder: folder, storedPath: dataPath, home: context.home)
        if let other = scan.records.first(where: { $0.bundleURL != record.bundleURL && mention.isIn($0.config) }) {
            return .failure(.mentioned(name: other.name))
        }
        do { try DataFolderOwnership.verifyUsable(folder) } catch { return .failure(.folderRefused(error.localizedDescription)) }

        let oldIdentifier = DataFolderOwnership.owner(of: folder) ?? ""
        guard isShortcutIdentifier(oldIdentifier) else { return .failure(.notAShortcutIdentifier(oldIdentifier)) }
        if let owner = scan.records.first(where: { $0.config.bundleIdentifier.caseInsensitiveCompare(oldIdentifier) == .orderedSame }) {
            return .failure(.usedInLibrary(identifier: oldIdentifier, name: owner.name))
        }
        if let app = context.installedApp(oldIdentifier) {
            return .failure(.installed(identifier: oldIdentifier, path: app.path))
        }
        return .success(Repair(record: record, folder: folder, oldIdentifier: oldIdentifier))
    }

    /// The data folder of every record except the one at `bundleURL` (nil leaves none out).
    static func dataPaths(of records: [ShortcutRecord], excluding bundleURL: URL?, home: URL) -> [String] {
        let excluded = bundleURL?.standardizedFileURL.path
        return records
            .filter { $0.bundleURL.standardizedFileURL.path != excluded }
            .compactMap { $0.config.effectiveDataPath(home: home) ?? LauncherEditorPolicy.commandHomePath(for: $0.config, home: home) }
    }

    /// Why nothing may change while the shortcut is in this state, or nil when it is not running.
    static func refusal(for state: RunningShortcutMonitor.LiveState) -> Refusal? {
        switch state {
        case .notRunning: nil
        case .running: .running
        case .unidentified(let path): .unidentifiedRunning(path: path)
        }
    }

    private static func isEligible(_ record: ShortcutRecord) -> Bool {
        record.config.kind == .app && !record.isForeign && !record.isLegacyCandidate
    }

    /// The prefix and a slug, the only form App Duplicator gives a shortcut's identifier.
    private static func isShortcutIdentifier(_ identifier: String) -> Bool {
        let prefix = ShortcutConfig.bundleIdentifierPrefix
        return identifier.hasPrefix(prefix) && ShortcutConfig.isValidSlug(String(identifier.dropFirst(prefix.count)))
    }

    // MARK: - Text

    static let buttonTitle = "Repair…"
    static let confirmationTitle = "Repair this data folder?"
    static let confirmButton = "Repair"
    static let saveFirstMessage = "Save or revert your changes before you repair the folder."
    static let repairedMessage = "The folder is repaired. Erase on quit is off for this shortcut; you can turn it on now."

    static func confirmationMessage(for repair: Repair) -> String {
        let name = repair.record.name
        return "\(repair.folder.path) is marked as belonging to \(repair.oldIdentifier). Continue only if no other shortcut uses this folder, including one kept outside your library folders, in a subfolder of one, or on a disk that is not connected.\n\nQuit “\(name)” first, including any copy of it. One that is still running could delete everything in this folder when it quits.\n\nThe folder will be marked as belonging to “\(name)”, and Erase on quit will be turned off. The repair itself deletes nothing. If you turn Erase on quit on later, everything in this folder is deleted each time “\(name)” quits."
    }
}
