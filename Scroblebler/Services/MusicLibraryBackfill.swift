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
    /// Play count of each library track as last seen, by MusicKit id
    private static let playCountsKey = "musicLibraryPlayCounts"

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
            let library = try await fetchRecentlyPlayed()
            let seenPlayCounts = UserDefaults.standard.dictionary(forKey: Self.playCountsKey) as? [String: Int]
            let tracks = Self.newPlays(in: library, seenPlayCounts: seenPlayCounts, now: Date())
            Logger.info("🎵 Found \(tracks.count) new plays among \(library.count) tracks from Music library", log: Logger.sync)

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

            var playCounts = seenPlayCounts ?? [:]
            for track in library { playCounts[track.id] = track.playCount }
            UserDefaults.standard.set(playCounts, forKey: Self.playCountsKey)

            if scrobbled > 0 {
                Logger.info("🎵 Music library backfill: scrobbled \(scrobbled) new tracks", log: Logger.sync)
            }
        } catch {
            Logger.error("Music library backfill failed: \(error)", log: Logger.sync)
        }
    }

    // MARK: - MusicKit

    struct MusicTrack {
        let id: String
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let lastPlayedDate: Date
        let playCount: Int
    }

    /// Tracks whose play count rose since the last run, whatever their play date: iCloud brings
    /// plays from other devices only when Music syncs, which can be days after they happened.
    /// On the first run there is nothing to compare with, so only the last 48 hours count.
    /// Several plays of one track between two runs give one scrobble: only the last has a date.
    static func newPlays(in tracks: [MusicTrack], seenPlayCounts: [String: Int]?, now: Date) -> [MusicTrack] {
        guard let seenPlayCounts else {
            let cutoff = now.addingTimeInterval(-172800) // 48 hours
            return tracks.filter { $0.lastPlayedDate > cutoff }
        }
        return tracks.filter { $0.playCount > (seenPlayCounts[$0.id] ?? 0) }
    }

    /// Fetch the most recently played tracks from the local Music library.
    private func fetchRecentlyPlayed() async throws -> [MusicTrack] {
        var request = MusicLibraryRequest<Song>()
        request.sort(by: \.lastPlayedDate, ascending: false)
        request.limit = 100

        let response = try await request.response()

        return response.items.compactMap { song -> MusicTrack? in
            guard let lastPlayed = song.lastPlayedDate else { return nil }

            return MusicTrack(
                id: song.id.rawValue,
                title: song.title,
                artist: song.artistName,
                album: song.albumTitle ?? "",
                duration: song.duration ?? 0,
                lastPlayedDate: lastPlayed,
                playCount: song.playCount ?? 0
            )
        }
    }
}
