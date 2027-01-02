import XCTest
@testable import Scroblebler

@MainActor
final class SpotifyPlayerTests: XCTestCase {
    private let store = ListenStore.shared

    override func setUp() async throws {
        for listen in try await store.getRecent(limit: 1000) {
            try await store.delete(id: listen.id!)
        }
        store.clearCurrentListen()
    }

    func testASongPlayedInSpotifyKeepsItsAddress() async throws {
        // Announced by Spotify 1.2.94 on 2026-12-31.
        SpotifyPlayer.remember([
            "Player State": "Playing", "Name": "Karma Police", "Artist": "Radiohead", "Album": "OK Computer",
            "Track ID": "spotify:track:63OQupATfueTdZMWTxW03A", "Duration": 264066
        ])

        await SyncEngine.shared.scrobble(listen(from: "com.spotify.client"))

        let saved = try await store.getRecent(limit: 1).first
        XCTAssertEqual(saved?.spotifyAddress, "spotify:track:63OQupATfueTdZMWTxW03A")
    }

    func testASongPlaysInTheAppItWasPlayedInOrTheLastOneUsed() async throws {
        let unused = try await HistoryPlay.player(for: listen(from: nil))
        XCTAssertEqual(unused, "com.apple.Music")

        _ = try await store.insert(listen(from: "com.apple.Music", at: 1_700_000_000))
        _ = try await store.insert(listen(from: "com.spotify.client", at: 1_700_001_000))
        _ = try await store.insert(listen(from: "com.google.Chrome", at: 1_700_002_000))

        let fromMusic = try await HistoryPlay.player(for: listen(from: "com.apple.Music"))
        XCTAssertEqual(fromMusic, "com.apple.Music")
        let imported = try await HistoryPlay.player(for: listen(from: nil))
        XCTAssertEqual(imported, "com.spotify.client")
        let fromBrowser = try await HistoryPlay.player(for: listen(from: "com.google.Chrome"))
        XCTAssertEqual(fromBrowser, "com.spotify.client")

        store.setCurrentListen(listen(from: "com.apple.Music"))
        let whileMusicPlays = try await HistoryPlay.player(for: listen(from: nil))
        XCTAssertEqual(whileMusicPlays, "com.apple.Music")
    }

    func testLookUpTakesTheFirstMatch() async throws {
        URLProtocol.registerClass(SpotifyLookupServer.self)
        defer { URLProtocol.unregisterClass(SpotifyLookupServer.self) }

        SpotifyLookupServer.ids = #""4ATqRSUOTSCRAVTHVL05qg", "07DvRMhMBY2ue8gMoWZdRP""#
        let found = try await SpotifyPlayer.lookUpAddress(for: listen(from: nil))
        XCTAssertEqual(found, "spotify:track:4ATqRSUOTSCRAVTHVL05qg")

        SpotifyLookupServer.ids = ""
        let missing = try await SpotifyPlayer.lookUpAddress(for: listen(from: nil))
        XCTAssertNil(missing)
    }

    func testTheAppKeepsRespondingWhileAPlayerAnswers() async throws {
        let start = Date()
        var responded: Date?
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { responded = Date() }

        let answer = try await HistoryPlay.run("delay 3\nreturn \"SUCCESS\"")

        XCTAssertEqual(answer, "SUCCESS")
        XCTAssertLessThan(try XCTUnwrap(responded).timeIntervalSince(start), 2)
    }

    private func listen(from app: String?, at time: Int = 1_700_000_000) -> Listen {
        .fromMediaPlayer(artist: "Radiohead", album: "OK Computer", track: "Karma Police", duration: 264, listenedAt: time, sourceBundle: app)
    }
}

/// Answers as labs.api.listenbrainz.org did on 2026-12-31.
private final class SpotifyLookupServer: URLProtocol {
    static var ids = ""

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "labs.api.listenbrainz.org" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = #"[{"recording_mbid": null, "artist_name": "Radiohead", "release_name": "OK Computer", "track_name": "Karma Police", "spotify_track_ids": [\#(Self.ids)]}]"#
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
