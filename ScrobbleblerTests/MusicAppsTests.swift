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

    func testOnlyAppsSwitchedOnShowAsNowPlaying() async {
        let savedCredentials = defaults.serviceCredentials
        defaults.serviceCredentials = [.lastfm, .listenbrainz].map {
            ServiceCredentials(service: $0, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)
        }
        for service in [ScrobbleService.lastfm, .listenbrainz] {
            ScrobbleManager.shared.client(for: service)?.setCredentials(username: "alice", sessionKey: "key")
        }
        URLProtocol.registerClass(NowPlayingServer.self)
        defer {
            URLProtocol.unregisterClass(NowPlayingServer.self)
            defaults.serviceCredentials = savedCredentials
        }

        defaults.toggleMusicApp(player, enabled: false)
        let whenOff = await servicesTold(playingFrom: player)
        XCTAssertEqual(whenOff, [])

        defaults.toggleMusicApp(player, enabled: true)
        let whenOn = await servicesTold(playingFrom: player)
        XCTAssertEqual(whenOn, ["api.listenbrainz.org", "ws.audioscrobbler.com"])
    }

    private func servicesTold(playingFrom app: String) async -> [String] {
        NowPlayingServer.hosts = []
        _ = await ScrobbleManager.shared.updateNowPlayingAll(listen: .fromMediaPlayer(
            artist: "Cher", album: "Believe", track: "Believe", duration: 240, listenedAt: 1_700_000_000, sourceBundle: app
        ))
        return NowPlayingServer.hosts.sorted()
    }

    private func shouldScrobble(from app: String) async -> Bool {
        await MusicValidator.shared.shouldScrobble(artist: "Cher", track: "Believe", album: "Believe", sourceBundle: app)
    }
}

/// Accepts every request and remembers which services were asked.
private final class NowPlayingServer: URLProtocol {
    static var hosts: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.hosts.append(request.url!.host!)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
