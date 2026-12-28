import XCTest
@testable import Scroblebler

@MainActor
final class MusicAppsTests: XCTestCase {
    private let defaults = Defaults.shared
    private let player = "com.spotify.client"
    private let browser = "com.google.Chrome"

    override func tearDown() async throws {
        defaults.toggleMusicApp(player, enabled: true)
        defaults.toggleMusicApp(browser, enabled: false)
    }

    func testTheSwitchDecidesWhatIsScrobbled() async {
        defaults.toggleMusicApp(player, enabled: false)
        defaults.toggleMusicApp(browser, enabled: true)

        let playerScrobbles = await shouldScrobble(from: player)
        let browserScrobbles = await shouldScrobble(from: browser)
        XCTAssertFalse(playerScrobbles)
        XCTAssertTrue(browserScrobbles)

        // A fresh Defaults reads what was persisted, as the app does after a relaunch.
        let relaunched = Defaults()
        XCTAssertFalse(relaunched.isMusicAppEnabled(player))
        XCTAssertTrue(relaunched.isMusicAppEnabled(browser))
    }

    func testOnlyKnownPlayersStartOn() async {
        let known = await shouldScrobble(from: "com.tidal.desktop")
        let unknown = await shouldScrobble(from: "com.example.new-player")
        XCTAssertTrue(known)
        XCTAssertFalse(unknown)
    }

    private func shouldScrobble(from app: String) async -> Bool {
        await MusicValidator.shared.shouldScrobble(artist: "Cher", track: "Believe", album: "Believe", sourceBundle: app)
    }
}
