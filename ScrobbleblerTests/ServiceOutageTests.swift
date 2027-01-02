import XCTest
@testable import Scroblebler

/// A play that couldn't be sent is given up after 3 refusals, but never because the service was down.
final class ServiceOutageTests: XCTestCase {
    override func setUp() {
        URLProtocol.registerClass(StubServer.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(StubServer.self)
    }

    /// Body recorded from ListenBrainz on 2026-12-29.
    func testListenBrainzOutageKeepsRetrying() async throws {
        let retries = try await isStillRetried(ListenBrainzClient(), .listenbrainz, status: 500, body: #"{"code":500,"error":"An unknown error occured."}"#)
        XCTAssertTrue(retries)
    }

    /// Start of the page ListenBrainz sent with HTTP 200 on 2026-12-31, without taking the play.
    func testListenBrainzBrowserCheckKeepsRetrying() async throws {
        let retries = try await isStillRetried(ListenBrainzClient(), .listenbrainz, status: 200, body: "<!DOCTYPE html><html><head><meta charset=\"utf-8\">\n<title>Verifying your browser</title>")
        XCTAssertTrue(retries)
    }

    func testListenBrainzRefusalGivesUp() async throws {
        let retries = try await isStillRetried(ListenBrainzClient(), .listenbrainz, status: 400, body: #"{"code":400,"error":"Invalid JSON document submitted."}"#)
        XCTAssertFalse(retries)
    }

    func testLastFmOutageKeepsRetrying() async throws {
        let retries = try await isStillRetried(LastFmClient(), .lastfm, status: 503, body: #"{"error":16,"message":"The service is temporarily unavailable, please try again."}"#)
        XCTAssertTrue(retries)
    }

    func testLastFmRefusalGivesUp() async throws {
        let retries = try await isStillRetried(LastFmClient(), .lastfm, status: 400, body: #"{"error":6,"message":"Invalid parameters"}"#)
        XCTAssertFalse(retries)
    }

    private func isStillRetried(_ client: ScrobbleClient, _ service: ScrobbleService, status: Int, body: String) async throws -> Bool {
        StubServer.status = status
        StubServer.body = Data(body.utf8)
        client.setCredentials(username: "user", sessionKey: "key")

        let track = Track.createTest(artist: "Vangelis", name: "Leo's Room \(UUID())", sourceService: service)
        let listen = try await ListenStore.shared.insert(Listen(
            id: nil, track: track.name, artist: track.artist, album: "", year: nil, duration: 141,
            listenedAt: Int(track.startedAt), services: [service.rawValue: ServiceSyncState(status: .pending)],
            loved: false, releaseMbid: nil, imageUrl: nil, artwork: nil, sourceBundle: nil,
            createdAt: Date.nowISO8601(), updatedAt: Date.nowISO8601()
        ))
        let id = try XCTUnwrap(listen.id)

        for _ in 1...3 {
            do {
                try await client.scrobble(track: track)
                XCTFail("The stubbed server accepted the play")
            } catch {
                try await ListenStore.shared.markFailed(listenId: id, service: service.rawValue, error: error)
            }
        }

        let retryable = try await ListenStore.shared.getRetryableFailed(service: service.rawValue, maxRetryCount: 3, retryAfterSeconds: -60)
        try await ListenStore.shared.delete(id: id)
        return retryable.contains { $0.id == id }
    }
}

private final class StubServer: URLProtocol {
    static var status = 200
    static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
