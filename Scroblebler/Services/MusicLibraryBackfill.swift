import Foundation
import MusicKit

/// Plays undone in the app. Undo deletes the listen, so without this the library backfill would
/// find nothing for the play in the database and scrobble it again.
enum UndonePlays {
    private static let key = "musicLibraryUndonePlays"
    /// A little longer than the backfill looks back
    private static let keep: TimeInterval = 31 * 86400

    static func remember(artist: String, track: String, listenedAt: Int) {
        UserDefaults.standard.set(adding(artist: artist, track: track, listenedAt: listenedAt, to: saved, now: Date()), forKey: key)
    }

    static func contains(artist: String, track: String, in range: ClosedRange<Int>) -> Bool {
        contains(artist: artist, track: track, in: range, plays: saved)
    }

    private static var saved: [String: [Int]] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] ?? [:]
    }

    /// The plays with this one added and those older than `keep` dropped
    static func adding(artist: String, track: String, listenedAt: Int, to plays: [String: [Int]], now: Date) -> [String: [Int]] {
        let oldest = Int(now.timeIntervalSince1970 - keep)
        var kept = plays.mapValues { $0.filter { $0 >= oldest } }.filter { !$0.value.isEmpty }
        kept[name(artist, track), default: []].append(listenedAt)
        return kept
    }

    static func contains(artist: String, track: String, in range: ClosedRange<Int>, plays: [String: [Int]]) -> Bool {
        plays[name(artist, track)]?.contains(where: range.contains) ?? false
    }

    private static func name(_ artist: String, _ track: String) -> String {
        "\(artist)\t\(track)".lowercased()
    }
}

/// Polls the local Music library via MusicKit for recently played tracks
/// and scrobbles any that weren't already captured by the real-time MediaRemote watcher.
/// This catches plays from iPhone, HomePod, CarPlay, etc. that sync via iCloud.
@available(macOS 14.0, *)
class MusicLibraryBackfill {
    static let shared = MusicLibraryBackfill()

    private let listenStore = ListenStore.shared

    private var isRunning = false
    private var timer: Timer?
    private static let pollInterval: TimeInterval = 300 // 5 minutes
    /// When the backfill first ran: no play before it is scrobbled
    private static let startKey = "musicLibraryBackfillStart"
    /// End times of the library plays already dealt with, so a listen deleted or renamed in the
    /// database later is not sent again
    private static let handledKey = "musicLibraryHandledPlays"
    /// Plays that reach the library later than this are left out
    private static let maxDelay: TimeInterval = 30 * 86400

    /// Start periodic backfill: runs immediately then every 5 minutes.
    @MainActor
    func start() {
        Task { @MainActor in await self.run() }

        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.run() }
        }
    }

    /// Run a single backfill cycle.
    @MainActor
    private func run() async {
        guard !isRunning else {
            Logger.debug("Music library backfill already running, skipping", log: Logger.sync)
            return
        }
        isRunning = true
        defer { isRunning = false }

        Logger.info("🎵 Music library backfill starting", log: Logger.sync)

        // Request MusicKit authorization if needed
        let status = await MusicAuthorization.request()
        guard status == .authorized else {
            Logger.error("MusicKit authorization denied: \(status)", log: Logger.sync)
            return
        }

        do {
            // A new install looks back 48 hours, not at the whole library history.
            let now = Date()
            let firstRun = UserDefaults.standard.object(forKey: Self.startKey) as? Date ?? now.addingTimeInterval(-172800)
            UserDefaults.standard.set(firstRun, forKey: Self.startKey)
            let since = max(firstRun, now.addingTimeInterval(-Self.maxDelay))
            var handled = Set(UserDefaults.standard.array(forKey: Self.handledKey) as? [Int] ?? [])

            Defaults.shared.addSeenMusicApp("com.apple.Music")
            let library = try await fetchRecentlyPlayed()
            let tracks = Self.plays(in: library, since: since, handled: handled)
            Logger.info("🎵 Found \(tracks.count) new plays since \(since) among \(library.count) tracks from Music library", log: Logger.sync)

            let scrobbled = try await scrobble(tracks, handled: &handled)

            let oldest = Int(since.timeIntervalSince1970)
            UserDefaults.standard.set(handled.filter { $0 >= oldest }.sorted(), forKey: Self.handledKey)

            if scrobbled > 0 {
                Logger.info("🎵 Music library backfill: scrobbled \(scrobbled) new tracks", log: Logger.sync)
            }
        } catch {
            Logger.error("Music library backfill failed: \(error)", log: Logger.sync)
        }
    }

    /// Scrobbles the plays the live recording missed. Returns how many.
    @MainActor
    func scrobble(_ tracks: [MusicTrack], handled: inout Set<Int>) async throws -> Int {
        var scrobbled = 0
        for track in tracks {
            let finishedAt = Int(track.lastPlayedDate.timeIntervalSince1970)
            let range = Self.startRange(finishedAt: finishedAt, duration: Int(track.duration))

            // The live recording scrobbles a play when the next song starts. Until then leave the
            // play unhandled: a later cycle takes it if that never happens.
            if let current = listenStore.currentListen, range.contains(current.listenedAt),
               current.canonicalKey == ListenIdentity.key(artist: track.artist, track: track.title) { continue }

            if try await listenStore.findStarted(artist: track.artist, track: track.title, in: range) == nil,
               !UndonePlays.contains(artist: track.artist, track: track.title, in: range) {
                let listen = Listen.fromMediaPlayer(
                    artist: track.artist,
                    album: track.album,
                    track: track.title,
                    duration: track.duration,
                    listenedAt: finishedAt - Int(track.duration),
                    sourceBundle: "com.apple.Music"
                )
                // Not stored: leave it unhandled so the next cycle tries again.
                guard await SyncEngine.shared.scrobble(listen) else { continue }
                scrobbled += 1
            }
            handled.insert(finishedAt)
        }
        return scrobbled
    }

    // MARK: - MusicKit

    struct MusicTrack {
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let lastPlayedDate: Date
    }

    /// Plays not dealt with yet, back to `since` rather than to the last run: iCloud brings plays
    /// from other devices only when Music syncs, which can be days after they happened.
    /// A play is known by its end time, which survives retagging the song in Music.
    static func plays(in tracks: [MusicTrack], since: Date, handled: Set<Int>) -> [MusicTrack] {
        tracks.filter { $0.lastPlayedDate > since && !handled.contains(Int($0.lastPlayedDate.timeIntervalSince1970)) }
    }

    /// Start times a stored listen of the same track may have for a library play that ended at
    /// `finishedAt`: the start Music implies (end minus length), or earlier when the play was
    /// paused, as long as the pause was shorter than the track. A listen that started earlier
    /// still belongs to an earlier play.
    static func startRange(finishedAt: Int, duration: Int) -> ClosedRange<Int> {
        let start = finishedAt - duration
        return (start - max(60, duration - 60))...(finishedAt + 60)
    }

    /// Fetch the most recently played tracks from the local Music library.
    private func fetchRecentlyPlayed() async throws -> [MusicTrack] {
        var request = MusicLibraryRequest<Song>()
        request.sort(by: \.lastPlayedDate, ascending: false)
        request.limit = 1000 // two weeks of plays synced at once can pass 100 songs

        let response = try await request.response()

        return response.items.compactMap { song -> MusicTrack? in
            guard let lastPlayed = song.lastPlayedDate else { return nil }

            return MusicTrack(
                title: song.title,
                artist: song.artistName,
                album: song.albumTitle ?? "",
                duration: song.duration ?? 0,
                lastPlayedDate: lastPlayed
            )
        }
    }
}
