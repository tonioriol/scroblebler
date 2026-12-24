import XCTest
@testable import Scroblebler

/// Answers Last.fm and Libre.fm API calls with canned responses, keyed by the API method,
/// or by "host method" to answer only one of the two.
/// Pending and error responses are the ones both servers really send (checked with curl on 2026-12-18):
/// Last.fm answers a token not yet approved with HTTP 403, Libre.fm with HTTP 200, both with error 14.
final class StubScrobbleAPI: URLProtocol {
    static var responses: [String: [(status: Int, body: String)]] = [:]
    static var calls: [String] = []
    /// "host method page" of each call, for tests that care who was asked for what.
    static var detailedCalls: [String] = []

    override class func canInit(with request: URLRequest) -> Bool {
        ["ws.audioscrobbler.com", "libre.fm", "mapper.listenbrainz.org"].contains(request.url?.host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = Self.formValue("method", in: request) ?? ""
        let host = request.url!.host!
        Self.calls.append(method)
        Self.detailedCalls.append("\(host) \(method) \(Self.formValue("page", in: request) ?? "-")")
        // The last response for a method repeats once the earlier ones are used up.
        let key = Self.responses["\(host) \(method)"] == nil ? method : "\(host) \(method)"
        // The mapper decides whether an imported track is music; here everything is.
        let fallback = host == "mapper.listenbrainz.org" ? (200, #"{"confidence": 1.0}"#) : (404, "{}")
        var queue = Self.responses[key] ?? [fallback]
        let response = queue.count > 1 ? queue.removeFirst() : queue[0]
        if Self.responses[key] != nil { Self.responses[key] = queue }

        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func formValue(_ name: String, in request: URLRequest) -> String? {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        return URLComponents(string: "?" + String(decoding: body, as: UTF8.self))?
            .queryItems?.first { $0.name == name }?.value
    }
}

final class ServiceLoginTests: XCTestCase {
    private let session = #"{"session":{"name":"alice","key":"session-key","subscriber":0}}"#
    private let proRequired = #"{"message":"Pro Required - The owner of this API key must have an active Pro subscription to call this method","error":33}"#

    override func setUp() {
        StubScrobbleAPI.responses = [:]
        StubScrobbleAPI.calls = []
        URLProtocol.registerClass(StubScrobbleAPI.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(StubScrobbleAPI.self)
    }

    private func pending(_ service: ScrobbleService) -> (status: Int, body: String) {
        service == .lastfm
            ? (403, #"{"message":"Unauthorized Token - This token has not been authorized","error":14}"#)
            : (200, #"{"error":14,"message":"This token has not yet been authorised"}"#)
    }

    private func client(_ service: ScrobbleService) -> LastFmClient {
        service == .lastfm ? LastFmClient() : LibreFmClient()
    }

    // MARK: - Client

    func testPendingTokenIsReportedAsNotYetAuthorized() async {
        for service in [ScrobbleService.lastfm, .librefm] {
            StubScrobbleAPI.responses = ["auth.getSession": [pending(service)]]
            do {
                _ = try await client(service).completeAuthentication(token: "token")
                XCTFail("\(service): a pending token must not complete")
            } catch LastFmClient.Error.apiError(14, _) {
            } catch {
                XCTFail("\(service): expected error 14, got \(error)")
            }
        }
    }

    func testApprovedTokenCompletesWhenUserInfoIsUnavailable() async throws {
        // Last.fm answers user.getInfo with error 33 since 2026-12-01 for keys without Pro;
        // Libre.fm's user.getInfo lacks fields Last.fm sends.
        let userInfo: [ScrobbleService: (Int, String)] = [
            .lastfm: (403, proRequired),
            .librefm: (200, #"{"user":{"name":"alice","url":"https:\/\/libre.fm\/user\/alice","playcount":"5"}}"#)
        ]
        for service in [ScrobbleService.lastfm, .librefm] {
            StubScrobbleAPI.responses = ["auth.getSession": [(200, session)], "user.getInfo": [userInfo[service]!]]
            let result = try await client(service).completeAuthentication(token: "token")
            XCTAssertEqual(result.username, "alice", "\(service)")
            XCTAssertEqual(result.sessionKey, "session-key", "\(service)")
        }
    }

    // MARK: - Polling until approval

    /// Runs body with no accounts connected, then puts back what the test home had.
    private func withCleanDefaults(_ body: () async throws -> Void) async rethrows {
        let savedCredentials = Defaults.shared.serviceCredentials
        let savedMainService = Defaults.shared.mainServicePreference
        Defaults.shared.serviceCredentials = []
        Defaults.shared.mainServicePreference = nil
        defer {
            Defaults.shared.serviceCredentials = savedCredentials
            Defaults.shared.mainServicePreference = savedMainService
        }
        try await body()
    }

    func testApprovalAfterPendingConnectsAndSurvivesRelaunch() async throws {
        for service in [ScrobbleService.lastfm, .librefm] {
            try await withCleanDefaults {
                StubScrobbleAPI.calls = []
                StubScrobbleAPI.responses = [
                    "auth.getSession": [pending(service), pending(service), (200, session)],
                    "user.getInfo": [(403, proRequired)]
                ]

                _ = try await ScrobbleManager().waitForAuthentication(service: service, token: "token", pollInterval: 1_000_000)

                XCTAssertEqual(StubScrobbleAPI.calls.filter { $0 == "auth.getSession" }.count, 3, "\(service)")
                // A fresh Defaults reads what was persisted, as the app does after a relaunch.
                let relaunched = Defaults()
                let credentials = relaunched.credentials(for: service)
                XCTAssertEqual(credentials?.username, "alice", "\(service)")
                XCTAssertEqual(credentials?.token, "session-key", "\(service)")
                XCTAssertEqual(credentials?.isEnabled, true, "\(service): the switch must be on")
                XCTAssertEqual(relaunched.mainServicePreference, service, "\(service)")
            }
        }
    }

    func testRefusedTokenStopsPollingWithTheServiceMessage() async {
        for service in [ScrobbleService.lastfm, .librefm] {
            await withCleanDefaults {
                StubScrobbleAPI.calls = []
                StubScrobbleAPI.responses = ["auth.getSession": [pending(service), (403, #"{"error":15,"message":"This token has expired"}"#)]]

                do {
                    _ = try await ScrobbleManager().waitForAuthentication(service: service, token: "token", pollInterval: 1_000_000)
                    XCTFail("\(service): a refused token must not connect")
                } catch {
                    XCTAssertEqual(error.localizedDescription, "This token has expired", "\(service)")
                }
                XCTAssertEqual(StubScrobbleAPI.calls.count, 2, "\(service): polling must stop")
                XCTAssertNil(Defaults().credentials(for: service), "\(service)")
            }
        }
    }

    func testCancelStopsPolling() async throws {
        for service in [ScrobbleService.lastfm, .librefm] {
            try await withCleanDefaults {
                StubScrobbleAPI.calls = []
                StubScrobbleAPI.responses = ["auth.getSession": [pending(service)]]

                let login = Task { try await ScrobbleManager().waitForAuthentication(service: service, token: "token", pollInterval: 1_000_000) }
                try await waitFor { StubScrobbleAPI.calls.count >= 2 }
                login.cancel()
                let result = await login.result
                XCTAssertThrowsError(try result.get(), "\(service)") { XCTAssert($0 is CancellationError, "\(service): \($0)") }

                // A request cut short by the cancel can still reach the stub just after; wait it out.
                try await Task.sleep(nanoseconds: 50_000_000)
                let callsAtCancel = StubScrobbleAPI.calls.count
                try await Task.sleep(nanoseconds: 100_000_000)
                XCTAssertEqual(StubScrobbleAPI.calls.count, callsAtCancel, "\(service): polling must stop")
                XCTAssertNil(Defaults().credentials(for: service), "\(service)")
            }
        }
    }
}
