import XCTest
@testable import Scroblebler

@available(macOS 14.0, *)
final class MusicLibraryBackfillTests: XCTestCase {
    private let since = Date(timeIntervalSince1970: 1_797_000_000)

    private func track(title: String = "Vienna", playedDaysAfterStart days: Double) -> MusicLibraryBackfill.MusicTrack {
        MusicLibraryBackfill.MusicTrack(
            title: title,
            artist: "Ultravox",
            album: "Vienna",
            duration: 279,
            lastPlayedDate: since.addingTimeInterval(days * 86400)
        )
    }

    /// iCloud brings plays from other devices only when Music syncs, which can be days later.
    func testPlayReachingTheLibraryDaysLateIsKeptWithItsOwnDate() {
        let late = track(playedDaysAfterStart: 3)

        let plays = MusicLibraryBackfill.plays(in: [late], since: since, handled: [])

        XCTAssertEqual(plays.map(\.lastPlayedDate), [late.lastPlayedDate])
    }

    /// A song that moves into the recent list (a newer one deleted, the library rebuilt)
    /// must not bring back a play from before the window.
    func testPlayBeforeTheWindowIsLeftOut() {
        XCTAssertTrue(MusicLibraryBackfill.plays(in: [track(playedDaysAfterStart: -1)], since: since, handled: []).isEmpty)
    }

    /// A play already dealt with stays dealt with when its listen is later deleted from the
    /// database or the song is retagged in Music, which keeps the played date.
    func testHandledPlayIsLeftOutEvenAfterARetag() {
        let played = track(playedDaysAfterStart: 1)
        let retagged = track(title: "Vienna (2008 Remaster)", playedDaysAfterStart: 1)

        let plays = MusicLibraryBackfill.plays(in: [retagged], since: since, handled: [Int(played.lastPlayedDate.timeIntervalSince1970)])

        XCTAssertTrue(plays.isEmpty)
    }

    /// Defixia (796 s) on 12 Dec 2026: the watcher stored it at its start, 19:18:20; after a
    /// 356 s pause Music recorded its end at 19:37:32, and the backfill stored it a second time
    /// at end minus length, 19:24:16.
    func testPausedPlayMatchesTheListenStoredAtItsStart() {
        let range = MusicLibraryBackfill.startRange(finishedAt: 1_797_104_252, duration: 796)

        XCTAssertTrue(range.contains(1_797_103_100))
    }

    /// Undo deletes the listen; the library still has the play and must not bring it back.
    func testUndonePlayStillMatchesTheLibraryPlay() {
        let plays = UndonePlays.adding(artist: "Ultravox", track: "Vienna", listenedAt: 1_797_000_000, to: [:], now: since)

        let range = MusicLibraryBackfill.startRange(finishedAt: 1_797_000_279, duration: 279)

        XCTAssertTrue(UndonePlays.contains(artist: "ULTRAVOX", track: "vienna", in: range, plays: plays))
        XCTAssertFalse(UndonePlays.contains(artist: "Ultravox", track: "Sleepwalk", in: range, plays: plays))
    }

    /// Plays older than the backfill looks back are dropped from the list.
    func testUndonePlaysOlderThanAMonthAreForgotten() {
        let old = 1_797_000_000 - 40 * 86400
        var plays = UndonePlays.adding(artist: "Ultravox", track: "Vienna", listenedAt: old, to: [:], now: since)
        plays = UndonePlays.adding(artist: "Ultravox", track: "Sleepwalk", listenedAt: 1_797_000_000, to: plays, now: since)

        XCTAssertFalse(UndonePlays.contains(artist: "Ultravox", track: "Vienna", in: old...old, plays: plays))
        XCTAssertTrue(UndonePlays.contains(artist: "Ultravox", track: "Sleepwalk", in: 1_797_000_000...1_797_000_000, plays: plays))
    }

    /// The same song played just before, back to back, is a separate play.
    func testEarlierPlayOfTheSameSongDoesNotMatch() {
        let range = MusicLibraryBackfill.startRange(finishedAt: 1_797_104_252, duration: 796)

        XCTAssertFalse(range.contains(1_797_104_252 - 2 * 796))
    }

    /// The library knows a play as soon as the song ends, the live recording scrobbles it when the
    /// next song starts. On 2026-12-31 a pause between the two scrobbled the play twice.
    @MainActor
    func testSongStillShownAsPlayingIsLeftToTheLiveRecording() async throws {
        let song = track(title: "Vienna \(UUID())", playedDaysAfterStart: 1)
        let finishedAt = Int(song.lastPlayedDate.timeIntervalSince1970)
        let live = Listen.fromMediaPlayer(
            artist: song.artist, album: song.album, track: song.title, duration: song.duration,
            listenedAt: finishedAt - 280, sourceBundle: "com.apple.Music"
        )
        let store = ListenStore.shared
        let anyTime = 0...Int.max
        var handled: Set<Int> = []

        store.setCurrentListen(live)
        _ = try await MusicLibraryBackfill.shared.scrobble([song], handled: &handled)
        store.clearCurrentListen()
        let whilePlaying = try await store.findStarted(artist: song.artist, track: song.title, in: anyTime)
        XCTAssertNil(whilePlaying)

        // The live recording never came, so the next cycle scrobbles the play.
        _ = try await MusicLibraryBackfill.shared.scrobble([song], handled: &handled)
        let afterwards = try await store.findStarted(artist: song.artist, track: song.title, in: anyTime)
        XCTAssertNotNil(afterwards)
        XCTAssertEqual(handled, [finishedAt])
    }

    /// Plays from other devices reach the Mac through the Music library too.
    @MainActor
    func testNothingIsScrobbledWhileMusicIsSwitchedOff() async throws {
        Defaults.shared.toggleMusicApp("com.apple.Music", enabled: false)
        defer { Defaults.shared.toggleMusicApp("com.apple.Music", enabled: true) }
        let song = track(title: "Vienna \(UUID())", playedDaysAfterStart: 1)
        var handled: Set<Int> = []

        _ = try await MusicLibraryBackfill.shared.scrobble([song], handled: &handled)

        let stored = try await ListenStore.shared.findStarted(artist: song.artist, track: song.title, in: 0...Int.max)
        XCTAssertNil(stored)
    }
}
