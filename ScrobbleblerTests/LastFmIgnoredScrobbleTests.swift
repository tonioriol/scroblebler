import XCTest
@testable import Scroblebler

/// Responses follow Last.fm's documented track.scrobble response
/// (last.fm/api/show/track.scrobble, last.fm/api/scrobbling#filtered-requests) in its JSON form.
final class LastFmIgnoredScrobbleTests: XCTestCase {
    private func response(code: String, text: String) -> Data {
        Data("""
        {"scrobbles":{"scrobble":{"track":{"corrected":"0","#text":"Vienna"},"artist":{"corrected":"0","#text":"Ultravox"},
        "timestamp":"1797000000","ignoredMessage":{"code":"\(code)","#text":"\(text)"}},"@attr":{"accepted":\(code == "0" ? 1 : 0),"ignored":\(code == "0" ? 0 : 1)}}}
        """.utf8)
    }

    func testIgnoredScrobbleGivesItsReason() {
        XCTAssertEqual(
            LastFmClient.ignoredReason(in: response(code: "3", text: "Timestamp too far in the past")),
            "Last.fm ignored the scrobble (code 3: Timestamp too far in the past)"
        )
    }

    func testAcceptedScrobbleIsNotIgnored() {
        XCTAssertNil(LastFmClient.ignoredReason(in: response(code: "0", text: "")))
    }
}
