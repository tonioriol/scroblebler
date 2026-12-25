import Foundation
import MusicKit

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
    /// When the backfill first ran: plays after it are scrobbled unless already stored
    private static let startKey = "musicLibraryBackfillStart"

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
            let start = UserDefaults.standard.object(forKey: Self.startKey) as? Date ?? Date().addingTimeInterval(-172800)
            UserDefaults.standard.set(start, forKey: Self.startKey)

            let library = try await fetchRecentlyPlayed()
            let tracks = Self.plays(in: library, since: start)
            Logger.info("🎵 Found \(tracks.count) plays since \(start) among \(library.count) tracks from Music library", log: Logger.sync)

            var scrobbled = 0
            for track in tracks {
                let finishedAt = Int(track.lastPlayedDate.timeIntervalSince1970)
                let startedAt = finishedAt - Int(track.duration)

                // Music.app's lastPlayedDate = when the track finished playing.
                // MediaRemote captures when it started. Check both to dedup.
                if let _ = try await listenStore.findByTimestamp(
                    artist: track.artist,
                    track: track.title,
                    timestamp: finishedAt
                ) {
                    continue
                }
                if let _ = try await listenStore.findByTimestamp(
                    artist: track.artist,
                    track: track.title,
                    timestamp: startedAt
                ) {
                    continue
                }

                let listen = Listen.fromMediaPlayer(
                    artist: track.artist,
                    album: track.album,
                    track: track.title,
                    duration: track.duration,
                    listenedAt: startedAt,
                    sourceBundle: "com.apple.Music"
                )

                await SyncEngine.shared.scrobble(listen)
                scrobbled += 1
            }

            if scrobbled > 0 {
                Logger.info("🎵 Music library backfill: scrobbled \(scrobbled) new tracks", log: Logger.sync)
            }
        } catch {
            Logger.error("Music library backfill failed: \(error)", log: Logger.sync)
        }
    }

    // MARK: - MusicKit

    struct MusicTrack {
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let lastPlayedDate: Date
    }

    /// Tracks last played after a fixed start, not after the last run: iCloud brings plays from
    /// other devices only when Music syncs, which can be days after they happened. Which of them
    /// were already scrobbled is the database's answer, checked in run().
    static func plays(in tracks: [MusicTrack], since start: Date) -> [MusicTrack] {
        tracks.filter { $0.lastPlayedDate > start }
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
