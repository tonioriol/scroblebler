import XCTest
@testable import Scroblebler

@available(macOS 14.0, *)
final class MusicLibraryBackfillTests: XCTestCase {
    private let now = Date()

    private func track(id: String = "1", playedDaysAgo: Double, playCount: Int) -> MusicLibraryBackfill.MusicTrack {
        MusicLibraryBackfill.MusicTrack(
            id: id,
            title: "Vienna",
            artist: "Ultravox",
            album: "Vienna",
            duration: 279,
            lastPlayedDate: now.addingTimeInterval(-playedDaysAgo * 86400),
            playCount: playCount
        )
    }

    /// iCloud brings plays from other devices only when Music syncs, which can be days later.
    func testPlayReachingTheLibraryDaysLateIsScrobbledWithItsOwnDate() {
        let late = track(playedDaysAgo: 3, playCount: 5)

        let plays = MusicLibraryBackfill.newPlays(in: [late], seenPlayCounts: ["1": 4], now: now)

        XCTAssertEqual(plays.map(\.lastPlayedDate), [late.lastPlayedDate])
    }

    func testPlayAlreadySeenIsNotScrobbledAgain() {
        let plays = MusicLibraryBackfill.newPlays(in: [track(playedDaysAgo: 0.1, playCount: 5)], seenPlayCounts: ["1": 5], now: now)

        XCTAssertTrue(plays.isEmpty)
    }

    /// With nothing to compare with yet, only the last 48 hours count, so a new install
    /// doesn't scrobble the whole library history.
    func testFirstRunScrobblesOnlyTheLast48Hours() {
        let recent = track(id: "1", playedDaysAgo: 1, playCount: 3)
        let old = track(id: "2", playedDaysAgo: 3, playCount: 9)

        let plays = MusicLibraryBackfill.newPlays(in: [recent, old], seenPlayCounts: nil, now: now)

        XCTAssertEqual(plays.map(\.id), ["1"])
    }
}
