import XCTest
@testable import DuplicatorCore
@testable import MacAppDuplicator

/// A renamed app shortcut keeps its data folder, so nothing else may be given that folder. Every folder here sits
/// under a temporary home.
@MainActor
final class RenamedShortcutDataFolderTests: XCTestCase {
    private var dir: URL!
    private var home: URL!
    private var out: URL!
    private var target: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var settings: AppSettings!
    private var library: ShortcutLibrary!
    private var state: AppState!

    private let workID = ShortcutConfig.bundleIdentifier(forSlug: "claude-work")

    override func setUp() async throws {
        dir = try makeAppTemporaryDirectory()
        home = dir.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        out = dir.appending(path: "out", directoryHint: .isDirectory)
        target = try writeFakeTarget(named: "Target", bundleIdentifier: "com.example.target", version: "1", in: dir)
        try FileManager.default.removeItem(at: target.appending(path: "Contents/MacOS/Target"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/ls"), to: target.appending(path: "Contents/MacOS/Target"))
        (defaults, suite) = makeTestDefaults()
        settings = AppSettings(defaults: defaults, defaultSigningIdentity: AppSettings.adHocIdentityName)
        settings.outputFolder = out
        library = ShortcutLibrary(settings: settings)
        let launcher = dir.appending(path: "Launcher")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: launcher)
        state = AppState(settings: settings, library: library, launcherBinary: launcher, home: home)
    }

    override func tearDown() async throws {
        library.stop()
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    private func defaultFolder(_ slug: String) -> URL {
        URL(fileURLWithPath: ShortcutConfig.defaultDataPath(forSlug: slug, home: home), isDirectory: true)
    }

    /// The data path is always explicit: the builder resolves a nil one against the real home.
    private func config(name: String, dataFolder: URL) -> ShortcutConfig {
        var config = makeConfig(name: name, targetPath: target.path)
        config.iconMode = .generated
        config.dataPath = dataFolder.path
        return config
    }

    private func createRecord(name: String, dataFolder: URL) async throws -> ShortcutRecord {
        let url = await state.create(config: config(name: name, dataFolder: dataFolder))
        return try XCTUnwrap(library.record(for: try XCTUnwrap(url)))
    }

    /// The state an earlier version's rename left behind: slug `claude-personal`, data in the folder of `claude-work`.
    private func createLegacyRenamedRecord() async throws -> ShortcutRecord {
        try await createRecord(name: "Claude Personal", dataFolder: defaultFolder("claude-work"))
    }

    private func wizard(name: String) -> WizardModel {
        let model = WizardModel(takenSlugs: SlugAllocator.takenSlugs(in: library.records), dataPathsInUse: state.dataPathsInUse(), home: home)
        model.selectTarget(target)
        model.name = name
        return model
    }

    /// Saves `record` under `name` the way the editor does. The draft carries the new name's slug and bundle
    /// identifier, as a re-slugged draft would, so the rename holds only if saving keeps the saved ones.
    private func rename(_ record: ShortcutRecord, to name: String) async throws -> ShortcutRecord {
        var draft = record.config
        draft.name = name
        draft.slug = ShortcutConfig.slug(for: name.trimmingCharacters(in: .whitespaces))
        draft.bundleIdentifier = ShortcutConfig.bundleIdentifier(forSlug: draft.slug)
        let saved = await state.save(record: record, config: HelperEditorPolicy.saveConfig(draft: draft, saved: record.config))
        XCTAssertTrue(saved)
        return try XCTUnwrap(state.selectedRecord)
    }

    // MARK: - Rename

    func testARenameKeepsTheSlugBundleIdentifierAndDataFolder() async throws {
        let folder = defaultFolder("claude-work")
        let record = try await createRecord(name: "Claude Work", dataFolder: folder)

        let renamed = try await rename(record, to: " Claude Personal ")

        XCTAssertEqual(renamed.config.name, "Claude Personal")
        XCTAssertEqual(renamed.bundleURL.lastPathComponent, "Claude Personal.app")
        XCTAssertEqual(renamed.config.slug, "claude-work")
        XCTAssertEqual(renamed.config.bundleIdentifier, workID)
        XCTAssertEqual(renamed.config.dataPath, folder.path)
        XCTAssertEqual(library.records.count, 1)
    }

    func testAfterARenameTheOldNameGetsItsOwnSlugAndFolder() async throws {
        let record = try await createRecord(name: "Claude Work", dataFolder: defaultFolder("claude-work"))
        let renamed = try await rename(record, to: "Claude Personal")

        let created = wizard(name: "Claude Work").makeConfig()
        XCTAssertEqual(created.slug, "claude-work-2")
        XCTAssertEqual(created.resolvingDefaultDataPath(home: home).dataPath, defaultFolder("claude-work-2").path)

        await state.duplicate(renamed, newName: "Claude Work")
        let copy = try XCTUnwrap(library.records.first { $0.name == "Claude Work" })
        XCTAssertEqual(copy.config.slug, "claude-work-2")
        XCTAssertEqual((copy.config.dataPath as NSString?)?.lastPathComponent, "claude-work-2")
    }

    // MARK: - A folder an earlier rename left in use

    func testTheWizardStepsAroundADataFolderAnotherShortcutUses() async throws {
        _ = try await createLegacyRenamedRecord()
        let created = wizard(name: "Claude Work").makeConfig()
        XCTAssertEqual(created.slug, "claude-work-2")
        XCTAssertEqual(created.bundleIdentifier, ShortcutConfig.bundleIdentifier(forSlug: "claude-work-2"))
    }

    func testDuplicateStepsAroundADataFolderAnotherShortcutUses() async throws {
        let legacy = try await createLegacyRenamedRecord()
        let other = try await createRecord(name: "Other", dataFolder: defaultFolder("other"))

        await state.duplicate(other, newName: "Claude Work")
        XCTAssertEqual(library.records.first { $0.name == "Claude Work" }?.config.slug, "claude-work-2")

        await state.duplicate(legacy, newName: "Claude-Work")
        XCTAssertEqual(library.records.first { $0.name == "Claude-Work" }?.config.slug, "claude-work-3")
    }
}
