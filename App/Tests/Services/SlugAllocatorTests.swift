import XCTest
@testable import DuplicatorCore
@testable import MacAppDuplicator

final class SlugAllocatorTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws { dir = try makeAppTemporaryDirectory() }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    func testFreeSlugIsReturnedUnchanged() {
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: []), "claude-work")
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: ["claude-home"]), "claude-work")
    }

    func testTakenSlugGetsTheSuffixTwo() {
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: ["claude-work"]), "claude-work-2")
    }

    func testSkipsToThreeWhenTwoIsTaken() {
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: ["claude-work", "claude-work-2"]), "claude-work-3")
    }

    func testTheFirstFreeSuffixWins() {
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: ["claude-work", "claude-work-3"]), "claude-work-2")
    }

    /// Launch Services compares bundle ids case-insensitively and the default data folder sits on a case-insensitive
    /// volume, so a hand-edited `Claude-Work` already occupies `claude-work`.
    func testMatchingIgnoresCase() {
        XCTAssertEqual(SlugAllocator.uniqueSlug(proposed: "claude-work", taken: ["Claude-Work"]), "claude-work-2")
    }

    func testTakenSlugsListsEveryRecord() throws {
        let workURL = try writeShortcutBundle(named: "Claude Work", in: dir, config: makeConfig(name: "Claude Work"))
        let homeURL = try writeShortcutBundle(named: "Claude Home", in: dir, config: makeConfig(name: "Claude Home"))
        let records = [try LibraryScanner.record(forBundleAt: workURL), try LibraryScanner.record(forBundleAt: homeURL)]
        XCTAssertEqual(SlugAllocator.takenSlugs(in: records), ["claude-work", "claude-home"])
    }

    // MARK: - Data folders in use

    private func slug(_ proposed: String, taken: Set<String> = [], dataPathsInUse: [String]) -> String {
        SlugAllocator.uniqueSlug(proposed: proposed, taken: taken, dataPathsInUse: dataPathsInUse, home: dir)
    }

    private func defaultPath(_ slug: String) -> String { ShortcutConfig.defaultDataPath(forSlug: slug, home: dir) }

    func testASlugWhoseDefaultFolderIsInUseIsSteppedAround() {
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [defaultPath("claude-work")]), "claude-work-2")
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [defaultPath("claude-home")]), "claude-work")
    }

    func testTheSuffixedSlugsAreCheckedForFoldersToo() {
        XCTAssertEqual(slug("claude-work", taken: ["claude-work"], dataPathsInUse: [defaultPath("claude-work-2")]), "claude-work-3")
    }

    func testDataFoldersCompareLikeTheDataPathGuard() throws {
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [defaultPath("Claude-Work")]), "claude-work-2", "case")
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [defaultPath("x") + "/../claude-work/"]), "claude-work-2", "not standardized")
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [defaultPath("claude-work") + "/profile"]), "claude-work-2", "a folder inside it")

        let folder = URL(fileURLWithPath: defaultPath("claude-work"), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertEqual(slug("claude-work", dataPathsInUse: [link.path]), "claude-work-2", "a link to it")
    }

    /// A hand-edited config can name the data root or a folder above it, which holds every default folder: counting it
    /// would leave no free slug at all.
    func testAPathThatHoldsEveryDefaultFolderIsIgnored() {
        let root = ShortcutConfig.dataRoot(home: dir).path
        XCTAssertEqual(slug("claude-work", dataPathsInUse: ["/", dir.path, root, "", "relative"]), "claude-work")
    }
}
