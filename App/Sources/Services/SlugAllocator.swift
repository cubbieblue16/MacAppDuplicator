import DuplicatorCore
import Foundation

/// Gives every shortcut in the library its own slug (final review M6). `ShortcutConfig.slug(for:)` folds
/// "Claude Work", "Claude-Work" and "claude  work" to the same `claude-work`; two shortcuts on one slug would share a
/// bundle id and a default data folder, which silently defeats separation. Core's `slug(for:)` stays unchanged: only
/// the app knows the library.
enum SlugAllocator {
    /// `proposed` when it is free, else `proposed-2`, `proposed-3`, … (the first free one). A slug is free when no slug
    /// in `taken` matches it and its default data folder is not, does not contain and is not inside a path in
    /// `dataPathsInUse`: a shortcut can use the default folder of a slug it does not have (0.8.3 and earlier gave a
    /// renamed app shortcut a new slug and left its data where it was).
    /// Slugs match ignoring case: Launch Services compares bundle ids case-insensitively and the default data folder
    /// sits on a case-insensitive volume, so `Claude-Work` already occupies `claude-work`. Folders compare as
    /// `CanonicalPath`s, like `DataPathGuard`.
    static func uniqueSlug(
        proposed: String, taken: Set<String>, dataPathsInUse: [String] = [],
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let occupied = Set(taken.map { $0.lowercased() })
        // A path that is or holds the data root overlaps every default folder, so it would leave no free slug.
        let dataRoot = CanonicalPath(ShortcutConfig.dataRoot(home: home).path)
        let usedFolders = dataPathsInUse.filter { $0.hasPrefix("/") }.map { CanonicalPath($0) }
            .filter { !$0.isSame(as: dataRoot) && !dataRoot.isInside($0) }
        func isFree(_ slug: String) -> Bool {
            guard !occupied.contains(slug.lowercased()) else { return false }
            let folder = CanonicalPath(ShortcutConfig.defaultDataPath(forSlug: slug, home: home))
            return !usedFolders.contains { $0.overlaps(folder) }
        }
        guard !isFree(proposed) else { return proposed }
        var suffix = 2
        while !isFree("\(proposed)-\(suffix)") { suffix += 1 }
        return "\(proposed)-\(suffix)"
    }

    /// The slugs `records` already use.
    static func takenSlugs(in records: [ShortcutRecord]) -> Set<String> {
        Set(records.map(\.config.slug))
    }
}
