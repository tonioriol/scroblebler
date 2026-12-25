import XCTest
@testable import Scroblebler

@available(macOS 14.0, *)
final class MusicLibraryBackfillTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_797_000_000)

    private func track(playedDaysAfterStart days: Double) -> MusicLibraryBackfill.MusicTrack {
        MusicLibraryBackfill.MusicTrack(
            title: "Vienna",
            artist: "Ultravox",
            album: "Vienna",
            duration: 279,
            lastPlayedDate: start.addingTimeInterval(days * 86400)
        )
    }

    /// iCloud brings plays from other devices only when Music syncs, which can be days later.
    func testPlayReachingTheLibraryDaysLateIsKeptWithItsOwnDate() {
        let late = track(playedDaysAfterStart: 3)

        XCTAssertEqual(MusicLibraryBackfill.plays(in: [late], since: start).map(\.lastPlayedDate), [late.lastPlayedDate])
    }

    /// A song that moves into the recent list (a newer one deleted, the library rebuilt)
    /// must not bring back a play from before the backfill started.
    func testPlayBeforeTheStartIsLeftOut() {
        XCTAssertTrue(MusicLibraryBackfill.plays(in: [track(playedDaysAfterStart: -1)], since: start).isEmpty)
    }
}
