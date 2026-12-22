import XCTest
@testable import MacAppDuplicator

/// The Sparkle keys of the built app's Info.plist (self-update design §4.2). `Bundle.main` is the app that hosts these
/// tests. A wrong feed address or public key in a released version cannot be repaired by an update.
final class UpdateConfigurationTests: XCTestCase {
    private func value(_ key: String) -> Any? { Bundle.main.object(forInfoDictionaryKey: key) }

    func testFeedIsTheAppcastOfTheLatestGitHubRelease() {
        XCTAssertEqual(
            value("SUFeedURL") as? String,
            "https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml"
        )
    }

    func testPublicKeyIsTheOwnersEdDSAKey() throws {
        let key = try XCTUnwrap(value("SUPublicEDKey") as? String)
        XCTAssertEqual(key, "ans0UTnfFf/uqXuPMwcccSk6uf0vjZ96OkcCpS43eFc=")
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
    }

    func testAutomaticChecksAreOff() {
        XCTAssertEqual(value("SUEnableAutomaticChecks") as? Bool, false)
    }

    func testSilentUpdatesAreNotAllowed() {
        XCTAssertEqual(value("SUAllowsAutomaticUpdates") as? Bool, false)
    }

    func testNoSystemProfileIsSent() {
        XCTAssertEqual(value("SUEnableSystemProfiling") as? Bool, false)
    }

    func testDownloadIsVerifiedBeforeItIsUnpacked() {
        XCTAssertEqual(value("SUVerifyUpdateBeforeExtraction") as? Bool, true)
    }

    /// The XPC services are deleted from the app (Sign Sparkle build phase), so nothing may ask for them.
    func testXPCServicesAreNotEnabled() {
        XCTAssertNil(value("SUEnableInstallerLauncherService"))
        XCTAssertNil(value("SUEnableDownloaderService"))
    }

    /// Sparkle's default of one day applies, and the signed feed is left for later (design §7.2).
    func testCheckIntervalAndSignedFeedAreLeftAtTheirDefaults() {
        XCTAssertNil(value("SUScheduledCheckInterval"))
        XCTAssertNil(value("SURequireSignedFeed"))
    }
}
