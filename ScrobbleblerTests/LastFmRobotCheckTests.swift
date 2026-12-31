import XCTest
@testable import Scroblebler

/// Last.fm's website answers some requests with a page that only a browser can get past.
final class LastFmRobotCheckTests: XCTestCase {
    private let website = URL(string: "https://www.last.fm/")!
    private var storedCookies: [HTTPCookie] = []

    private func client() -> LastFmWebClient {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = [RobotCheckPage.self]
        return LastFmWebClient(username: "alice", configuration: configuration)
    }

    private func store(cookie name: String) {
        let cookie = HTTPCookie(properties: [.domain: "www.last.fm", .path: "/", .name: name, .value: "stored"])!
        HTTPCookieStorage.shared.setCookie(cookie)
        storedCookies.append(cookie)
    }

    override func setUp() {
        RobotCheckPage.methods = []
        // Left by another run, they would change what a new user sees.
        HTTPCookieStorage.shared.cookies(for: website)?.forEach(HTTPCookieStorage.shared.deleteCookie)
    }

    override func tearDown() {
        storedCookies.forEach(HTTPCookieStorage.shared.deleteCookie)
        storedCookies = []
    }

    func testNewUserIsToldAndThePasswordIsNotSent() async {
        do {
            try await client().authenticate(username: "alice", password: "secret")
            XCTFail("The login page never came")
        } catch LastFmWebClient.Error.robotCheck {
            XCTAssertEqual(RobotCheckPage.methods, ["GET"])
        } catch {
            XCTFail("Expected the robot check, got \(error)")
        }
    }

    func testStoredLoginStillWorks() async throws {
        store(cookie: "csrftoken")
        store(cookie: "sessionid")
        let client = client()
        try await client.authenticate(username: "alice", password: "secret")
        XCTAssertTrue(client.isAuthenticated)
    }

    func testDeletingReportsTheRobotCheck() async {
        store(cookie: "csrftoken")
        do {
            try await client().deleteScrobble(username: "alice", artist: "Cher", track: "Believe", timestamp: 1)
            XCTFail("Nothing was deleted")
        } catch LastFmWebClient.Error.robotCheck {
        } catch {
            XCTFail("Expected the robot check, got \(error)")
        }
    }
}

/// Answers every request with the start of the page Last.fm sent to a new install on 2026-12-31.
private final class RobotCheckPage: URLProtocol {
    static var methods: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.methods.append(request.httpMethod ?? "")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("<!doctype html><html><head><title>Client Challenge</title></head></html>".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
