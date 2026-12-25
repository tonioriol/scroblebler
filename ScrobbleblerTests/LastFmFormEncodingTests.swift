import XCTest
@testable import Scroblebler

final class LastFmFormEncodingTests: XCTestCase {
    /// Last.fm checks api_sig against the values it decodes, so each value must arrive exactly
    /// as it was signed. A changed newline gave error 13 "Invalid method signature".
    func testValuesArriveAsSigned() {
        for value in ["Line one\nLine two", "Tom & Jerry + C++ 100%", "AC/DC – What?", "Björk 東京 🎵"] {
            let decoded = LastFmClient.escape(value)
                .replacingOccurrences(of: "+", with: " ")
                .removingPercentEncoding

            XCTAssertEqual(decoded, value)
        }
    }
}
