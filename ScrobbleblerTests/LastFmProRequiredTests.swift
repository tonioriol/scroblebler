import XCTest
@testable import Scroblebler

/// Since 2026-12-01 Last.fm refuses everything except auth, scrobble and now playing for API keys
/// whose owner has no Pro subscription.
final class LastFmProRequiredTests: XCTestCase {
    /// Recorded from track.getInfo with the app's key on 2026-12-24.
    private let proRequired = (status: 403, body: #"{"message":"Pro Required - The owner of this API key must have an active Pro subscription to call this method","error":33}"#)
    private let recentTracks = (status: 200, body: ##"{"recenttracks":{"track":[{"name":"Believe","artist":{"#text":"Cher"},"album":{"#text":"Believe"},"date":{"uts":"1700000000"}}]}}"##)

    private var savedCredentials: [ServiceCredentials] = []
    private let lastfm = ServiceCredentials(service: .lastfm, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)
    private let librefm = ServiceCredentials(service: .librefm, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)

    override func setUp() {
        savedCredentials = Defaults.shared.serviceCredentials
        Defaults.shared.serviceCredentials = [lastfm, librefm]
        for service in [ScrobbleService.lastfm, .librefm] {
            ScrobbleManager.shared.client(for: service)?.setCredentials(username: "alice", sessionKey: "key")
        }
        StubScrobbleAPI.calls = []
        StubScrobbleAPI.detailedCalls = []
        URLProtocol.registerClass(StubScrobbleAPI.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(StubScrobbleAPI.self)
        Defaults.shared.serviceCredentials = savedCredentials
    }

    func testHistoryStillLoadsFromTheOtherServices() async throws {
        // Last.fm is asked first, then Libre.fm; the last answer repeats.
        StubScrobbleAPI.responses = ["user.getRecentTracks": [proRequired, recentTracks]]
        var services = [lastfm, librefm]

        let first = try await ScrobbleManager.shared.fetchRecentTracks(services: &services, limit: 50, page: 1)
        XCTAssertEqual(first.map(\.service), [.librefm])
        XCTAssertEqual(first.first?.tracks.map(\.name), ["Believe"])

        let second = try await ScrobbleManager.shared.fetchRecentTracks(services: &services, limit: 50, page: 2)
        XCTAssertEqual(second.map(\.service), [.librefm])
        XCTAssertEqual(StubScrobbleAPI.calls.count, 3, "Last.fm must not be asked again for the next page")
    }

    func testHistoryFailsWhenOnlyLastFmIsEnabled() async {
        StubScrobbleAPI.responses = ["user.getRecentTracks": [proRequired]]
        var services = [lastfm]
        do {
            _ = try await ScrobbleManager.shared.fetchRecentTracks(services: &services, limit: 50, page: 1)
            XCTFail("An empty page would look like the end of the history")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Last.fm now limits this feature to apps with a Pro subscription.")
        }
    }

    func testQueuedLoveStillReachesTheOtherServices() async throws {
        StubScrobbleAPI.responses = ["track.love": [proRequired, (200, "{}")]]

        try await Reachability.shared.executeOperation(
            .love(artist: "Cher", track: "Believe", loved: true, services: [.lastfm, .librefm])
        )

        XCTAssertEqual(StubScrobbleAPI.detailedCalls, ["ws.audioscrobbler.com track.love -", "libre.fm track.love -"])
    }
}
