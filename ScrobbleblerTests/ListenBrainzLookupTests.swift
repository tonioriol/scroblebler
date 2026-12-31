import XCTest
@testable import Scroblebler

@MainActor
final class ListenBrainzLookupTests: XCTestCase {
    private let match = (status: 200, body: #"{"recording_mbid":"8f3471b5-7e6a-48da-86a9-c1c07a0f47ae","recording_name":"Never Gonna Give You Up"}"#)
    private let noMatch = (status: 200, body: "{}")

    override func setUp() async throws {
        ListenBrainzServer.lovedMbid = nil
        ScrobbleManager.shared.client(for: .listenbrainz)?.setCredentials(username: "alice", sessionKey: "key")
        URLProtocol.registerClass(ListenBrainzServer.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(ListenBrainzServer.self)
    }

    func testLoveIsSentForTheSongListenBrainzMatched() async throws {
        ListenBrainzServer.lookup = match
        let client = ListenBrainzClient()
        client.setCredentials(username: "alice", sessionKey: "key")

        try await client.updateLove(artist: "Rick Astley", track: "Never Gonna Give You Up", loved: true)

        XCTAssertEqual(ListenBrainzServer.lovedMbid, "8f3471b5-7e6a-48da-86a9-c1c07a0f47ae")
    }

    func testAnImportedSongWithoutAlbumIsDroppedOnlyWhenListenBrainzDoesNotKnowIt() async {
        ListenBrainzServer.lookup = match
        let known = await isImported("Known song")
        XCTAssertTrue(known)

        ListenBrainzServer.lookup = noMatch
        let unknown = await isImported("Some video")
        XCTAssertFalse(unknown)
    }

    func testNoAnswerKeepsTheSongAndIsNotRemembered() async {
        // Recorded on 2026-12-29.
        ListenBrainzServer.lookup = (500, #"{"code":500,"error":"An unknown error occured."}"#)
        let duringOutage = await isImported("Another video")
        XCTAssertTrue(duringOutage)

        ListenBrainzServer.lookup = noMatch
        let afterOutage = await isImported("Another video")
        XCTAssertFalse(afterOutage)
    }

    func testAnErrorReplyIsNotTheEndOfTheHistory() async {
        let client = ListenBrainzClient()
        client.setCredentials(username: "alice", sessionKey: "key")

        do {
            let tracks = try await client.getRecentTracks(limit: 50, page: 1)
            XCTFail("An error reply must not read as \(tracks.count) tracks")
        } catch ListenBrainzClient.Error.serverError {
        } catch {
            XCTFail("Expected the server's error, got \(error)")
        }
    }

    private func isImported(_ track: String) async -> Bool {
        await MusicValidator.shared.shouldScrobble(artist: "Lookup Test", track: track, album: "", sourceBundle: nil)
    }
}

/// Answers as api.listenbrainz.org does: a lookup needs the token, and one without a match is an empty object
/// (get_mbid_mapping in listenbrainz-server's metadata_api.py, read on 2026-12-31).
private final class ListenBrainzServer: URLProtocol {
    static var lookup = (status: 200, body: "{}")
    static var lovedMbid: String?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var answer = (status: 404, body: "{}")
        if request.url!.path == "/1/user/alice/listens" {
            answer = (429, #"{"code":429,"error":"Too many requests."}"#)
        } else if request.value(forHTTPHeaderField: "Authorization") != "Token key" {
            answer.status = 401
        } else if request.url!.absoluteString.hasPrefix("https://api.listenbrainz.org/1/metadata/lookup/?artist_name=") {
            answer = Self.lookup
        } else if request.url!.path == "/1/feedback/recording-feedback" {
            Self.lovedMbid = sentJSON()?["recording_mbid"] as? String
            answer = (200, #"{"status":"ok"}"#)
        }

        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func sentJSON() -> [String: Any]? {
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        return try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
    }
}
