import Synchronization
import XCTest
@testable import DuplicatorCore
@testable import MacAppDuplicator

/// Repair… rewrites a data folder's owner marker, which later lets Erase on quit empty that folder. Every condition that
/// must hold has a test that breaks only that one. All folders sit under a temporary home, and neither the installed
/// apps nor the running shortcuts of this Mac are read.
@MainActor
final class DataFolderRepairTests: XCTestCase {
    private typealias Refusal = DataFolderRepairPolicy.Refusal

    private var dir: URL!
    private var home: URL!
    private var out: URL!
    private var target: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var settings: AppSettings!
    private var library: ShortcutLibrary!
    private var state: AppState!
    private let running = RunningPaths()
    /// Bundle identifiers with a running application, and the executables of the running processes.
    private var runningApplications: Set<String> = []
    private let executables = RunningPaths()

    /// What the marker holds after an earlier version renamed `claude-work` to `claude-personal`.
    private let oldID = ShortcutConfig.bundleIdentifier(forSlug: "claude-work")
    private let newID = ShortcutConfig.bundleIdentifier(forSlug: "claude-personal")

    override func setUp() async throws {
        dir = try makeAppTemporaryDirectory()
        home = dir.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        out = dir.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        target = try writeFakeTarget(named: "Target", bundleIdentifier: "com.example.target", version: "1", in: dir)
        try FileManager.default.removeItem(at: target.appending(path: "Contents/MacOS/Target"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/ls"), to: target.appending(path: "Contents/MacOS/Target"))
        (defaults, suite) = makeTestDefaults()
        settings = AppSettings(defaults: defaults, defaultSigningIdentity: AppSettings.adHocIdentityName)
        settings.outputFolder = out
        let (running, executables) = (running, executables)
        library = ShortcutLibrary(settings: settings, monitor: RunningShortcutMonitor(
            probe: { running.paths }, identifierProbe: { [] },
            applicationProbe: { [weak self] in self?.runningApplications.contains($0) ?? false },
            executableProbe: { Array(executables.paths) }))
        let launcher = dir.appending(path: "Launcher")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: launcher)
        state = AppState(settings: settings, library: library, launcherBinary: launcher, home: home)
        state.installedApp = { _ in nil }
    }

    override func tearDown() async throws {
        library.stop()
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: dir)
    }

    // MARK: - Fixtures

    /// A stubbed probe's answer; it runs off the main actor.
    private final class RunningPaths: Sendable {
        private let storage = Mutex<@Sendable () -> Set<String>>({ [] })
        var paths: Set<String> { storage.withLock { $0 }() }
        func set(_ probe: @escaping @Sendable () -> Set<String>) { storage.withLock { $0 = probe } }
    }

    private func defaultFolder(_ slug: String) -> URL {
        URL(fileURLWithPath: ShortcutConfig.defaultDataPath(forSlug: slug, home: home), isDirectory: true)
    }

    @discardableResult
    private func makeDataFolder(_ folder: URL, marker: String?) throws -> URL {
        try DataFolderOwnership.createOrVerify(folder)
        if let marker { try DataFolderOwnership.claim(folder, bundleIdentifier: marker) }
        return folder
    }

    private func config(name: String, dataFolder: URL) -> ShortcutConfig {
        var config = makeConfig(name: name, targetPath: target.path)
        config.iconMode = .generated
        config.dataPath = dataFolder.path
        return config
    }

    private func create(_ config: ShortcutConfig) async throws -> ShortcutRecord {
        let url = await state.create(config: config)
        return try XCTUnwrap(library.record(for: try XCTUnwrap(url)))
    }

    /// The state an earlier version's rename left behind: slug `claude-personal`, data in `claude-work`'s folder, whose
    /// marker still names `claude-work`.
    private func createRenamed(folder: URL? = nil, marker: String? = nil, eraseOnQuit: Bool = false) async throws -> ShortcutRecord {
        let folder = try makeDataFolder(folder ?? defaultFolder("claude-work"), marker: marker ?? oldID)
        try Data("logins".utf8).write(to: folder.appending(path: "data.txt"))
        var config = config(name: "Claude Personal", dataFolder: folder)
        config.eraseOnQuit = eraseOnQuit
        return try await create(config)
    }

    private func owner(_ record: ShortcutRecord) throws -> String? {
        DataFolderOwnership.owner(of: URL(fileURLWithPath: try XCTUnwrap(record.config.dataPath), isDirectory: true))
    }

    private func eraseCheck(_ record: ShortcutRecord) throws -> Result<URL, EraseOnQuitRefusal> {
        EraseOnQuitPolicy.check(dataPath: try XCTUnwrap(record.config.dataPath), home: home, bundleIdentifier: record.config.bundleIdentifier)
    }

    private func infoData(_ record: ShortcutRecord) throws -> Data {
        try Data(contentsOf: record.bundleURL.appending(path: "Contents/Info.plist"))
    }

    private func onDisk(_ record: ShortcutRecord) throws -> ShortcutRecord {
        try LibraryScanner.record(forBundleAt: record.bundleURL, trust: settings.scanTrust)
    }

    /// Asks for the repair and expects `refusal`, then confirms a repair that was fine earlier and expects the same:
    /// both steps run every check, and neither changes the marker or the shortcut.
    private func assertRefused(
        _ record: ShortcutRecord, _ refusal: Refusal, confirming confirmed: DataFolderRepairPolicy.Repair? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let marker = try owner(record)
        let info = try infoData(record)
        let message = try XCTUnwrap(refusal.errorDescription, file: file, line: line)

        let repair = await state.dataFolderRepair(for: record)
        XCTAssertNil(repair, file: file, line: line)
        XCTAssertEqual(state.pendingError?.message, message, file: file, line: line)

        state.pendingError = nil
        let folder = URL(fileURLWithPath: try XCTUnwrap(record.config.dataPath), isDirectory: true)
        let stale = confirmed ?? DataFolderRepairPolicy.Repair(record: record, folder: folder, oldIdentifier: marker ?? "")
        let repaired = await state.repairDataFolder(stale)
        XCTAssertFalse(repaired, file: file, line: line)
        XCTAssertEqual(state.pendingError?.message, message, file: file, line: line)

        XCTAssertEqual(try owner(record), marker, file: file, line: line)
        XCTAssertEqual(try infoData(record), info, file: file, line: line)
    }

    // MARK: - Repair

    func testRepairRewritesTheMarkerAndLeavesEraseOnQuitOffUntilTheUserTurnsItOn() async throws {
        let record = try await createRenamed()
        XCTAssertEqual(try eraseCheck(record), .failure(.ownerMarkerMismatch))
        XCTAssertTrue(DataFolderRepairPolicy.isOffered(for: record, home: home))

        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        XCTAssertEqual(repair.oldIdentifier, oldID)
        XCTAssertEqual(CanonicalPath(repair.folder.path).path, CanonicalPath(defaultFolder("claude-work").path).path)
        XCTAssertEqual(try owner(record), oldID, "asking changes nothing")

        let repaired = await state.repairDataFolder(repair)
        XCTAssertTrue(repaired)
        XCTAssertNil(state.pendingError)

        XCTAssertEqual(try owner(record), newID)
        let saved = try XCTUnwrap(state.selectedRecord)
        XCTAssertEqual(saved.config, record.config)
        XCTAssertFalse(saved.config.eraseOnQuit)
        XCTAssertFalse(saved.isForeign)
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: saved, home: home))
        let names = try FileManager.default.contentsOfDirectory(atPath: defaultFolder("claude-work").path)
        XCTAssertEqual(Set(names), [DataFolderOwnership.markerFileName, "data.txt"])

        // Only now can the user turn it on, and the helper's own check then accepts the folder.
        XCTAssertEqual(HelperEditorPolicy.eraseCheck(for: saved.config, home: home), .allowed)
        var turnedOn = saved.config
        turnedOn.eraseOnQuit = true
        let savedOn = await state.save(record: saved, config: turnedOn)
        XCTAssertTrue(savedOn)
        guard case .success = try eraseCheck(try XCTUnwrap(state.selectedRecord)) else { return XCTFail("the erase check still refuses the folder") }
    }

    /// BLOCKER 2 of the automatic version: a shortcut that already had Erase on quit on started to erase.
    func testAShortcutWithEraseOnQuitOnEndsWithItOff() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        XCTAssertTrue(record.config.eraseOnQuit)

        let offered = await state.dataFolderRepair(for: record)
        let repaired = await state.repairDataFolder(try XCTUnwrap(offered))

        XCTAssertTrue(repaired)
        XCTAssertEqual(try owner(record), newID)
        var expected = record.config
        expected.eraseOnQuit = false
        XCTAssertEqual(try onDisk(record).config, expected)
        XCTAssertEqual(library.record(for: record.bundleURL)?.config, expected)
    }

    // MARK: - Condition 1: a complete scan of its own

    func testRefusesWhenTheScanReportsAWarning() async throws {
        let record = try await createRenamed()
        let broken = out.appending(path: "Broken.app/Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: broken.appending(path: "Info.plist"))
        let warnings = LibraryScanner().scan(folders: [out], trust: settings.scanTrust).warnings
        XCTAssertEqual(warnings.count, 1)
        try await assertRefused(record, .incompleteScan(warnings))
    }

    func testRefusesWhenALibraryFolderCannotBeRead() async throws {
        let record = try await createRenamed()
        let unmounted = dir.appending(path: "unmounted", directoryHint: .isDirectory)
        settings.libraryFolders = [unmounted]
        await library.rescan()
        XCTAssertEqual(library.warnings, [], "the sidebar keeps treating a missing folder as normal")
        try await assertRefused(record, .incompleteScan([unmounted.path]))
    }

    func testRefusesWhenAnAppsShortcutSettingsAreNotADictionary() async throws {
        let record = try await createRenamed()
        let odd = try writeShortcutBundle(
            named: "Odd", in: out, config: config(name: "Odd", dataFolder: defaultFolder("odd")),
            extraInfo: [ShortcutConfig.infoPlistKey: "damaged"])
        let skipped = LibraryScanner().scan(folders: [out]).skipped
        XCTAssertEqual(skipped.map(\.lastPathComponent), [odd.lastPathComponent])
        try await assertRefused(record, .incompleteScan(skipped.map(\.path)))
    }

    /// NIT 1: `library.records` can be older than the disk, or the newest rescan can still be running.
    func testUsesItsOwnScanAndNotTheLibrarysRecords() async throws {
        let record = try await createRenamed()
        let owner = config(name: "Claude Work", dataFolder: defaultFolder("elsewhere"))
        XCTAssertEqual(owner.bundleIdentifier, oldID)
        try writeShortcutBundle(named: "Claude Work", in: out, config: owner)
        XCTAssertEqual(library.records.count, 1, "the library has not seen the owner yet")
        try await assertRefused(record, .usedInLibrary(identifier: oldID, name: "Claude Work"))
    }

    func testRefusesAShortcutThatIsNoLongerInTheLibrary() async throws {
        let record = try await createRenamed()
        let moved = dir.appending(path: "Moved.app", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: record.bundleURL, to: moved)
        let repair = await state.dataFolderRepair(for: record)
        XCTAssertNil(repair)
        XCTAssertEqual(state.pendingError?.message, Refusal.notFound.errorDescription)
        XCTAssertEqual(try owner(record), oldID)
    }

    // MARK: - Condition 2: the marker names an App Duplicator shortcut

    func testRefusesAMarkerThatDoesNotNameAShortcut() async throws {
        for (index, marker) in ["com.example.other", ShortcutConfig.bundleIdentifierPrefix, "\(oldID)\nand more"].enumerated() {
            let folder = defaultFolder("folder-\(index)")
            try makeDataFolder(folder, marker: marker)
            var config = config(name: "Shortcut \(index)", dataFolder: folder)
            config.eraseOnQuit = false
            let record = try await create(config)
            let found = try XCTUnwrap(DataFolderOwnership.owner(of: folder))
            try await assertRefused(record, .notAShortcutIdentifier(found))
        }
    }

    // MARK: - Condition 3: no other shortcut in the library

    func testRefusesWhenAShortcutInTheLibraryHasTheOldIdentifierInAnyCase() async throws {
        let record = try await createRenamed()
        var owner = config(name: "Owner", dataFolder: defaultFolder("elsewhere"))
        owner.bundleIdentifier = oldID.uppercased()
        try writeShortcutBundle(named: "Owner", in: out, config: owner)
        try await assertRefused(record, .usedInLibrary(identifier: oldID, name: "Owner"))
    }

    func testRefusesWhenAnotherShortcutsDataFolderOverlaps() async throws {
        let folder = home.appending(path: "Data/Claude/work", directoryHint: .isDirectory)
        let record = try await createRenamed(folder: folder)
        let shown = CanonicalPath(folder.path).path
        for other in [folder, folder.appending(path: "inner"), folder.deletingLastPathComponent()] {
            let bundle = try writeShortcutBundle(named: "Other", in: out, config: config(name: "Other", dataFolder: other))
            let message = try XCTUnwrap(DataPathGuardError.usedByAnotherShortcut(shown).errorDescription)
            try await assertRefused(record, .folderRefused(message))
            try FileManager.default.removeItem(at: bundle)
        }
    }

    // MARK: - Condition 4: no installed app

    func testRefusesWhenAnInstalledAppHasTheOldIdentifier() async throws {
        let record = try await createRenamed()
        let asked = Mutex<[String]>([])
        state.installedApp = { identifier in
            asked.withLock { $0.append(identifier) }
            return URL(fileURLWithPath: "/Applications/Claude Work.app")
        }
        try await assertRefused(record, .installed(identifier: oldID, path: "/Applications/Claude Work.app"))
        XCTAssertEqual(asked.withLock { Set($0) }, [oldID])
    }

    // MARK: - Condition 5: a usable folder whose only problem is the marker

    func testRefusesAFolderOtherUsersCanChange() async throws {
        let record = try await createRenamed()
        let folder = defaultFolder("claude-work")
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        let message = try XCTUnwrap(DataFolderError.writableByOthers(CanonicalPath(folder.path).path).errorDescription)
        try await assertRefused(record, .folderRefused(message))
    }

    func testRefusesWhenEraseOnQuitIsRefusedForAnotherReason() async throws {
        let folder = home.appending(path: "Data", directoryHint: .isDirectory)
        let record = try await createRenamed(folder: folder)
        XCTAssertEqual(try eraseCheck(record), .failure(.homeChild))
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: record, home: home))
        try await assertRefused(record, .eraseRefused(EraseOnQuitRefusal.homeChild.logReason))
    }

    /// The data-path rules cover more than the erase rules: here the folder holds a library folder.
    func testRefusesAFolderTheDataPathRulesRefuse() async throws {
        let folder = home.appending(path: "Data/Claude/work", directoryHint: .isDirectory)
        let record = try await createRenamed(folder: folder)
        let inner = folder.appending(path: "Shortcuts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        settings.libraryFolders = [inner]
        XCTAssertEqual(try eraseCheck(record), .failure(.ownerMarkerMismatch))
        guard case .failure(let error) = state.validateDataPath(folder.path, targetPath: target.path, excluding: record.bundleURL) else {
            return XCTFail("the fixture folder passes the data-path rules")
        }
        try await assertRefused(record, .folderRefused(error.localizedDescription))
    }

    func testRefusesAFolderAlreadyMarkedForTheShortcut() async throws {
        let record = try await createRenamed(marker: newID)
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: record, home: home))
        try await assertRefused(record, .notNeeded)
    }

    // MARK: - Condition 6: not running

    func testRefusesWhileTheShortcutIsRunning() async throws {
        let record = try await createRenamed()
        let path = record.bundleURL.standardizedFileURL.path
        running.set { [path] }
        XCTAssertFalse(library.isRunning(record), "the monitor has not noticed the launch yet")
        try await assertRefused(record, .running)
    }

    /// A launch between the check and the save read the settings with Erase on quit still on.
    func testRefusesWhenTheShortcutIsLaunchedDuringTheSave() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let bundle = record.bundleURL
        running.set {
            let isOn = (try? LibraryScanner.record(forBundleAt: bundle))?.config.eraseOnQuit ?? false
            return isOn ? [] : [bundle.standardizedFileURL.path]
        }

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertEqual(state.pendingError?.message, Refusal.running.errorDescription)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try onDisk(record).config, record.config)
    }

    /// The System Launch helper is the shortcut's own process: it has no `MAD_SHORTCUT_BUNDLE`, and Launch Services lists
    /// it under the shortcut's identifier. Its erase path was fixed at launch, so a repair now would make it erase.
    func testRefusesWhileTheSystemLaunchHelperRuns() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        runningApplications = [record.config.bundleIdentifier]
        try await assertRefused(record, .running, confirming: repair)
    }

    /// Renamed in Finder while its helper runs: the helper's environment has the old path, the kernel has the new one.
    func testRefusesWhileAProcessRunsFromARenamedBundle() async throws {
        let created = try await createRenamed(eraseOnQuit: true)
        let renamed = out.appending(path: "Renamed.app", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: created.bundleURL, to: renamed)
        await library.rescan()
        let record = try XCTUnwrap(library.record(for: renamed))
        executables.set { [renamed.path + "/Contents/MacOS/Launcher"] }
        try await assertRefused(record, .running)
    }

    func testRefusesWhenTheHelperStartsDuringTheSave() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let bundle = record.bundleURL
        executables.set {
            let isOn = (try? LibraryScanner.record(forBundleAt: bundle))?.config.eraseOnQuit ?? false
            return isOn ? [] : [bundle.path + "/Contents/MacOS/Launcher"]
        }

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertEqual(state.pendingError?.message, Refusal.running.errorDescription)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try onDisk(record).config, record.config)
    }

    /// A copy kept elsewhere has the same identifier, so its helper would accept the repaired marker too.
    func testRefusesWhileACopyOutsideTheLibraryRuns() async throws {
        let record = try await createRenamed()
        let copy = dir.appending(path: "Copy.app", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: record.bundleURL, to: copy)
        running.set { [copy.path] }
        try await assertRefused(record, .running)
    }

    func testAnotherShortcutThatRunsDoesNotPreventARepair() async throws {
        let record = try await createRenamed()
        let other = try await create(config(name: "Other", dataFolder: defaultFolder("other")))
        let path = other.bundleURL.path
        running.set { [path] }
        executables.set { [path + "/Contents/MacOS/Launcher"] }
        runningApplications = [other.config.bundleIdentifier]
        let repair = await state.dataFolderRepair(for: record)
        XCTAssertNotNil(repair, state.pendingError?.message ?? "")
    }

    /// Moved and then written again while its helper runs: nothing says which shortcut the helper belongs to.
    func testRefusesWhileARunningShortcutCannotBeIdentified() async throws {
        let record = try await createRenamed()
        let gone = out.appending(path: "Gone.app").path
        running.set { [gone] }
        try await assertRefused(record, .unidentifiedRunning(path: gone))
    }

    // MARK: - Another shortcut names the folder in its settings

    func testRefusesWhenAnotherShortcutsArgumentsOrVariablesNameTheFolder() async throws {
        let record = try await createRenamed()
        let folder = defaultFolder("claude-work").path
        let link = dir.appending(path: "link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder)
        let relative = String(folder.dropFirst(home.path.count))
        let mentions: [(inout ShortcutConfig) -> Void] = [
            { $0.arguments = [folder] },
            { $0.arguments = ["--verbose", "--user-data-dir=\(folder)"] },
            { $0.arguments = ["--user-data-dir=\"\(folder.uppercased())/Profile 1\""] },
            { $0.arguments = ["--user-data-dir=\(link)"] },
            { $0.arguments = [URL(fileURLWithPath: folder).absoluteString] },
            { $0.environment = ["DATA_DIR": folder + "/"] },
            { $0.environment = ["DATA_DIR": "~" + relative] },
            { $0.environment = ["SEARCH": "/usr/bin:$HOME\(relative):/bin"] },
            { $0.newWindowCommand = "open --dir \(folder.replacingOccurrences(of: " ", with: "\\ ")) && true" },
        ]
        for (index, mention) in mentions.enumerated() {
            var config = config(name: "Other", dataFolder: defaultFolder("other"))
            mention(&config)
            let url = try writeShortcutBundle(named: "Other", in: out, config: config)
            let repair = await state.dataFolderRepair(for: record)
            XCTAssertNil(repair, "mention \(index)")
            try await assertRefused(record, .mentioned(name: "Other"))
            try FileManager.default.removeItem(at: url)
        }

        var file = makeConfig(name: "Other", targetPath: target.path)
        file.kind = .folder
        file.file = FileConfig(path: folder + "/Exports")
        let fileURL = try writeShortcutBundle(named: "Other", in: out, config: file)
        try await assertRefused(record, .mentioned(name: "Other"))
        try FileManager.default.removeItem(at: fileURL)

        var command = makeConfig(name: "Other", targetPath: target.path)
        command.kind = .cli
        command.cli = CLIConfig(executablePath: "/bin/ls", workingDirectory: "~" + relative)
        try writeShortcutBundle(named: "Other", in: out, config: command)
        try await assertRefused(record, .mentioned(name: "Other"))
    }

    func testSettingsThatNameAnotherFolderDoNotPreventARepair() async throws {
        let record = try await createRenamed()
        let folder = defaultFolder("claude-work").path
        var config = config(name: "Other", dataFolder: defaultFolder("other"))
        config.arguments = ["--user-data-dir=\(folder)-2", "--home=\(home.path)", "/", "--flag"]
        config.environment = ["DIR": home.path, "NOTE": "claude-work"]
        try writeShortcutBundle(named: "Other", in: out, config: config)
        let repair = await state.dataFolderRepair(for: record)
        XCTAssertNotNil(repair, state.pendingError?.message ?? "")
    }

    // MARK: - The editor's button

    func testTheButtonAppearsBesideTheRefusalOnly() async throws {
        let off = try await createRenamed()
        guard case .refused(let refusal) = HelperEditorPolicy.eraseCheck(for: off.config, home: home) else { return XCTFail("not refused") }
        XCTAssertNil(DataFolderRepairPolicy.offerMessage(for: off, draft: off.config, eraseMessage: nil, home: home))
        XCTAssertEqual(DataFolderRepairPolicy.offerMessage(for: off, draft: off.config, eraseMessage: refusal, home: home), refusal)

        var on = off
        on.config.eraseOnQuit = true
        XCTAssertEqual(DataFolderRepairPolicy.offerMessage(for: on, draft: on.config, eraseMessage: nil, home: home), refusal)

        var otherFolder = off.config
        otherFolder.dataPath = defaultFolder("elsewhere").path
        XCTAssertNil(DataFolderRepairPolicy.offerMessage(for: off, draft: otherFolder, eraseMessage: "refused", home: home))
    }

    func testDiagnosticsPointsToTheRepairOnlyWhereItIsOffered() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let text = HelperEditorPolicy.eraseText(for: record.config, home: home, canRepair: DataFolderRepairPolicy.isOffered(for: record, home: home))
        XCTAssertTrue(text.hasSuffix("To repair this, choose Repair… under Erase on quit in the editor."), text)

        var foreign = record
        foreign.provenance = .foreign(reason: "test")
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: foreign, home: home))
        XCTAssertFalse(HelperEditorPolicy.eraseText(for: record.config, home: home).contains("Repair"))
    }

    func testTheConfirmationNamesTheFolderTheOldIdentifierAndEraseOnQuit() async throws {
        let record = try await createRenamed()
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let message = DataFolderRepairPolicy.confirmationMessage(for: repair)
        for part in [repair.folder.path, oldID, "“Claude Personal”", "Erase on quit will be turned off", "Quit “Claude Personal” first", "subfolder"] {
            XCTAssertTrue(message.contains(part), part)
        }
    }

    // MARK: - Only shortcuts created here

    func testRefusesForeignAndEarlierShortcutsAndDisabledData() async throws {
        try makeDataFolder(defaultFolder("claude-work"), marker: oldID)
        var config = config(name: "Claude Personal", dataFolder: defaultFolder("claude-work"))
        let foreignURL = try writeShortcutBundle(
            named: "Claude Personal", in: out, config: config, extraInfo: [ShortcutConfig.installTokenInfoPlistKey: "another install"])
        await library.rescan()
        let foreign = try XCTUnwrap(library.record(for: foreignURL))
        XCTAssertTrue(foreign.isForeign)
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: foreign, home: home))
        try await assertRefused(foreign, .notCreatedHere)
        try FileManager.default.removeItem(at: foreignURL)

        let legacyURL = try writeShortcutBundle(named: "Claude Personal", in: out, config: config)
        try adHocSignFixture(legacyURL)
        await library.rescan()
        let legacy = try XCTUnwrap(library.record(for: legacyURL))
        XCTAssertTrue(legacy.isLegacyCandidate)
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: legacy, home: home))
        try await assertRefused(legacy, .notCreatedHere)
        try FileManager.default.removeItem(at: legacyURL)

        config.dataMode = .disabled
        let disabled = try await create(config)
        XCTAssertFalse(DataFolderRepairPolicy.isOffered(for: disabled, home: home))
        try await assertRefused(disabled, .notNeeded)
    }

    // MARK: - The confirmation

    func testRefusesWhenTheMarkerOrTheFolderChangedAfterTheUserConfirmed() async throws {
        let record = try await createRenamed()
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let another = ShortcutConfig.bundleIdentifier(forSlug: "another")
        let marker = defaultFolder("claude-work").appending(path: DataFolderOwnership.markerFileName)
        try Data(another.utf8).write(to: marker, options: .atomic)

        let first = await state.repairDataFolder(repair)
        XCTAssertFalse(first)
        XCTAssertEqual(state.pendingError?.message, Refusal.changedSinceConfirmation.errorDescription)
        XCTAssertEqual(try owner(record), another)

        let otherFolder = DataFolderRepairPolicy.Repair(record: record, folder: defaultFolder("elsewhere"), oldIdentifier: another)
        state.pendingError = nil
        let second = await state.repairDataFolder(otherFolder)
        XCTAssertFalse(second)
        XCTAssertEqual(state.pendingError?.message, Refusal.changedSinceConfirmation.errorDescription)
        XCTAssertEqual(try owner(record), another)
    }

    // MARK: - Failures leave the shortcut as it was (NIT 4)

    func testAFolderThatCannotBeWrittenLeavesTheShortcutUntouched() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let info = try infoData(record)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let folder = defaultFolder("claude-work")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertNotNil(state.pendingError)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try infoData(record), info)
    }

    /// The locked marker fails after the shortcut was saved with Erase on quit off, so the save is undone.
    func testAMarkerThatCannotBeReplacedPutsTheSettingsBack() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let folder = defaultFolder("claude-work")
        let marker = folder.appending(path: DataFolderOwnership.markerFileName)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: marker.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: marker.path) }

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertNotNil(state.pendingError)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try onDisk(record).config, record.config)
        XCTAssertEqual(library.record(for: record.bundleURL)?.config, record.config)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), [DataFolderOwnership.markerFileName, "data.txt"])
    }

    func testASaveThatFailsLeavesTheMarkerAlone() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let info = try infoData(record)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        try FileManager.default.removeItem(at: target)

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertNotNil(state.pendingError)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try infoData(record), info)
        let names = try FileManager.default.contentsOfDirectory(atPath: defaultFolder("claude-work").path)
        XCTAssertEqual(Set(names), [DataFolderOwnership.markerFileName, "data.txt"])
    }

    /// Cuts the launcher that goes into bundles short, which `codesign` refuses: the bundle is on disk again by then, with
    /// Erase on quit off and no signature.
    private func makeSigningFail() throws {
        let echo = try Data(contentsOf: URL(fileURLWithPath: "/bin/echo"))
        XCTAssertEqual(Array(echo.prefix(4)), [0xCA, 0xFE, 0xBA, 0xBE], "not a universal binary")
        let slice = echo[16..<20].reduce(0) { $0 << 8 | Int($1) }
        try echo[slice..<slice + 5000].write(to: dir.appending(path: "Launcher"))
    }

    func testASigningFailureAfterTheSavePutsTheShortcutBack() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        let info = try infoData(record)
        let signature = CodeSignature.of(bundleAt: record.bundleURL)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        try makeSigningFail()

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertNotNil(state.pendingError)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try infoData(record), info)
        XCTAssertEqual(CodeSignature.of(bundleAt: record.bundleURL), signature)
        XCTAssertEqual(library.record(for: record.bundleURL)?.config, record.config)
        XCTAssertEqual(state.selectedRecord?.config, record.config)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [record.bundleURL.lastPathComponent])
    }

    /// The save writes the bundle under the shortcut's name, so a bundle renamed in Finder would be there twice.
    func testASigningFailureWithARenamedBundleLeavesNoSecondCopy() async throws {
        let created = try await createRenamed(eraseOnQuit: true)
        let renamed = out.appending(path: "Renamed.app", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: created.bundleURL, to: renamed)
        await library.rescan()
        let record = try XCTUnwrap(library.record(for: renamed))
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        try makeSigningFail()

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertEqual(try owner(record), oldID)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), ["Renamed.app"])
        XCTAssertEqual(try onDisk(record).config, record.config)
        XCTAssertEqual(state.selectedRecord?.config, record.config)
    }

    /// Starts the shortcut after the save, which makes the repair stop, and locks the library folder so that the
    /// shortcut cannot be put back. `change` edits the bundle first. Returns the message.
    private func failedUndoMessage(change: @escaping @Sendable (URL) throws -> Void = { _ in }) async throws -> String {
        let record = try await createRenamed(eraseOnQuit: true)
        let offered = await state.dataFolderRepair(for: record)
        let repair = try XCTUnwrap(offered)
        let bundle = record.bundleURL
        let folder = out!
        running.set {
            guard (try? LibraryScanner.record(forBundleAt: bundle))?.config.eraseOnQuit == false else { return [] }
            try? change(bundle)
            try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            return [bundle.standardizedFileURL.path]
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        let repaired = await state.repairDataFolder(repair)

        XCTAssertFalse(repaired)
        XCTAssertEqual(try owner(record), oldID)
        let message = try XCTUnwrap(state.pendingError?.message)
        XCTAssertTrue(message.hasPrefix(try XCTUnwrap(Refusal.running.errorDescription)), message)
        return message
    }

    func testAFailedUndoSaysThatEraseOnQuitIsOffWhenItIs() async throws {
        let message = try await failedUndoMessage()
        XCTAssertTrue(message.contains("Erase on quit is now off"), message)
    }

    func testAFailedUndoSaysThatEraseOnQuitIsOnWhenItIs() async throws {
        let message = try await failedUndoMessage { bundle in
            let info = bundle.appending(path: "Contents/Info.plist")
            let plist = try XCTUnwrap(NSMutableDictionary(contentsOf: info))
            let config = try XCTUnwrap((plist[ShortcutConfig.infoPlistKey] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary)
            config["eraseOnQuit"] = true
            plist[ShortcutConfig.infoPlistKey] = config
            try plist.write(to: info)
        }
        XCTAssertTrue(message.contains("Erase on quit is still on"), message)
        XCTAssertFalse(message.contains("now off"), message)
    }

    func testAFailedUndoSaysThatTheShortcutCannotBeReadWhenItCannot() async throws {
        let message = try await failedUndoMessage { try Data("junk".utf8).write(to: $0.appending(path: "Contents/Info.plist")) }
        XCTAssertTrue(message.contains("can no longer be read"), message)
        XCTAssertFalse(message.contains("Erase on quit is"), message)
    }

    // MARK: - Nothing repairs on its own

    func testSaveAndRegenerateNeverRepair() async throws {
        let record = try await createRenamed(eraseOnQuit: true)
        var draft = record.config
        draft.languageCode = "fr"
        let saved = await state.save(record: record, config: draft)
        XCTAssertTrue(saved)
        XCTAssertEqual(try owner(record), oldID)

        await state.regenerate(try XCTUnwrap(library.record(for: record.bundleURL)))
        XCTAssertNil(state.pendingError)
        XCTAssertEqual(try owner(record), oldID)
    }

    func testRebuildAllNeverRepairs() async throws {
        try makeDataFolder(defaultFolder("claude-work"), marker: oldID)
        let config = config(name: "Claude Personal", dataFolder: defaultFolder("claude-work"))
        let bundle = try writeShortcutBundle(
            named: "Claude Personal", in: out, config: config, engineVersion: 0,
            extraInfo: [ShortcutConfig.installTokenInfoPlistKey: settings.installToken])
        try adHocSignFixture(bundle)
        await library.rescan()

        let results = await state.rebuildAll()

        XCTAssertEqual(results.map(\.outcome), [.rebuilt])
        XCTAssertEqual(DataFolderOwnership.owner(of: defaultFolder("claude-work")), oldID)
    }

    func testTrustNeverRepairs() async throws {
        try makeDataFolder(defaultFolder("claude-work"), marker: oldID)
        let config = config(name: "Claude Personal", dataFolder: defaultFolder("claude-work"))
        let bundle = try writeShortcutBundle(named: "Claude Personal", in: out, config: config)
        try adHocSignFixture(bundle)
        await library.rescan()

        await state.regenerate(try XCTUnwrap(library.record(for: bundle)))
        let trusted = await state.approveForeignShortcut(try XCTUnwrap(state.pendingForeignApproval))

        XCTAssertTrue(trusted)
        XCTAssertEqual(library.record(for: bundle)?.isForeign, false)
        XCTAssertEqual(DataFolderOwnership.owner(of: defaultFolder("claude-work")), oldID)
    }

    func testTrustAllNeverRepairs() async throws {
        try makeDataFolder(defaultFolder("claude-work"), marker: oldID)
        let config = config(name: "Claude Personal", dataFolder: defaultFolder("claude-work"))
        let bundle = try writeShortcutBundle(named: "Claude Personal", in: out, config: config)
        try adHocSignFixture(bundle)
        await library.rescan()

        await state.reviewLegacyShortcuts()
        let results = await state.trustLegacyShortcuts(try XCTUnwrap(state.pendingLegacyTrustReview))

        XCTAssertEqual(results.map(\.outcome), [.rebuilt])
        XCTAssertEqual(DataFolderOwnership.owner(of: defaultFolder("claude-work")), oldID)
    }
}
