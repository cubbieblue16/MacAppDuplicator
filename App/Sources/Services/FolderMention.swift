import DuplicatorCore
import Foundation

/// Finds a folder named in a shortcut's free-form settings, such as `--user-data-dir=/path` in its arguments. Nothing
/// says what an app does with these, so any text that names the folder, or something in it, counts as using it. A
/// folder that contains it does not: the home folder is in many settings.
nonisolated struct FolderMention {
    private let folder: CanonicalPath
    private let home: URL
    /// The folder's path as resolved and as stored, in comparison form.
    private let spellings: Set<String>

    /// Characters that can stand between a path and other text.
    private static let separators: Set<Character> = ["=", ":", ";", ",", " ", "\t", "\n", "\"", "'", "`", "(", ")", "[", "]", "{", "}", "<", ">", "|", "&"]
    /// `PATH_MAX`; no longer text can be one path.
    private static let longestPath = 1024

    init(folder: URL, storedPath: String, home: URL) {
        self.folder = CanonicalPath(folder.path)
        self.home = home
        spellings = Set([folder.path, URL(fileURLWithPath: storedPath).standardizedFileURL.path].map(CanonicalPath.fold))
    }

    func isIn(_ config: ShortcutConfig) -> Bool {
        var texts = config.arguments + config.environment.values
        texts += [config.newWindowCommand, config.file?.path, config.cli?.executablePath, config.cli?.workingDirectory].compactMap(\.self)
        texts += config.cli?.arguments ?? []
        return texts.contains(where: isIn)
    }

    private func isIn(_ text: String) -> Bool {
        let readings = Set([text, text.removingPercentEncoding ?? text, text.replacingOccurrences(of: "\\", with: "")].map(expandingHome))
        return readings.contains { namesSpelling($0) || namesResolvedPath($0) }
    }

    private func expandingHome(_ text: String) -> String {
        var expanded = text
        for scheme in ["file://localhost/", "file:///"] {
            expanded = expanded.replacingOccurrences(of: scheme, with: "/", options: .caseInsensitive)
        }
        for variable in ["${HOME}", "$HOME"] { expanded = expanded.replacingOccurrences(of: variable, with: home.path) }
        var result = ""
        var previous: Character?
        for character in expanded {
            result += character == "~" && Self.isSeparator(previous) ? home.path : String(character)
            previous = character
        }
        return result
    }

    /// The folder's own path anywhere in the text, whatever comes before it.
    private func namesSpelling(_ text: String) -> Bool {
        let folded = CanonicalPath.fold(text)
        return spellings.contains { spelling in
            folded.ranges(of: spelling).contains { range in
                range.upperBound == folded.endIndex || folded[range.upperBound] == "/" || Self.isSeparator(folded[range.upperBound])
            }
        }
    }

    /// Any absolute path in the text that leads to the folder another way, such as through a symbolic link. A path may
    /// contain separators, so each one is tried as its end.
    private func namesResolvedPath(_ text: String) -> Bool {
        let characters = Array(text)
        for start in characters.indices where characters[start] == "/" && (start == 0 || Self.isSeparator(characters[start - 1])) {
            let limit = min(characters.count, start + Self.longestPath)
            for end in start + 1...limit where end == characters.count || Self.isSeparator(characters[end]) {
                let path = CanonicalPath(String(characters[start..<end]))
                if path.isSame(as: folder) || path.isInside(folder) { return true }
            }
        }
        return false
    }

    private static func isSeparator(_ character: Character?) -> Bool {
        character.map(separators.contains) ?? true
    }
}
