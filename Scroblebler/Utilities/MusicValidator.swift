import Foundation

/// Validates whether a track is real music before scrobbling.
///
/// Plays from an app follow that app's switch in the settings. Imported history has no app:
/// what has an album is music, the rest is music unless ListenBrainz doesn't know the song.
actor MusicValidator {
    static let shared = MusicValidator()

    /// Known music player bundles, scrobbled unless the user switches them off.
    static let trustedPlayers: Set<String> = [
        "com.apple.Music",
        "com.spotify.client",
        "com.roon.Roon",
        "tv.plex.desktop",
        "tv.plex.plexamp",
        "com.plexapp.plexamp",
        "com.tidal.desktop",
        "com.amazon.music",
        "com.deezer.macOS",
        "com.qobuz.desktop",  // publishes Now Playing only with qobuz-now-playing installed
        "com.clementine-player.clementine",
        "org.videolan.vlc",
        "com.vox.vox",
        "com.coppertino.Vox",
        "io.foobar2000.player",
        "com.doppler-music.Doppler",
    ]

    // MARK: - Cache

    private var cache: [String: Bool] = [:]  // artist|track → is music
    private let maxCacheSize = 500

    // MARK: - Public API

    /// Returns `true` if the track should be scrobbled.
    ///
    /// - Plays from an app are scrobbled if that app is on in the settings, without validation.
    /// - Cached results are returned immediately.
    /// - Otherwise an album or an earlier scrobble is enough, and ListenBrainz is asked last.
    func shouldScrobble(artist: String, track: String, album: String, sourceBundle: String?) async -> Bool {
        // 1. Known source → the user's choice in the settings
        //    (browsers, Discord, Zoom, etc. start off — Web Scrobbler handles browser music)
        if let sourceBundle {
            let isEnabled = await MainActor.run { Defaults.shared.isMusicAppEnabled(sourceBundle) }
            if !isEnabled {
                Logger.info("MusicValidator: source '\(sourceBundle)' is off — blocking \(artist) - \(track)", log: Logger.playback)
            }
            return isEnabled
        }

        let key = cacheKey(artist: artist, track: track)

        // 2. Cache hit
        if let cached = cache[key] {
            Logger.debug("MusicValidator cache \(cached ? "HIT ✅" : "HIT ❌"): \(artist) - \(track)", log: Logger.playback)
            return cached
        }

        guard !artist.isEmpty, !track.isEmpty else { return false }

        // 3. Has an album → music (videos and podcasts rarely do)
        if !album.isEmpty { return true }

        // 4. Scrobbled before → music
        if await wasScrobbledBefore(artist: artist, track: track) { return true }

        // 5. Ask ListenBrainz. Without an answer keep the song: a stray video can be deleted,
        //    a dropped song goes unnoticed.
        guard let client = ScrobbleManager.shared.client(for: .listenbrainz) as? ListenBrainzClient else { return true }
        do {
            let isMusic = try await client.lookupRecording(artist: artist, track: cleanTitle(track)) != nil
            Logger.info("MusicValidator: ListenBrainz \(isMusic ? "knows" : "doesn't know, blocking") \(artist) - \(track)", log: Logger.playback)
            cacheResult(key: key, isMusic: isMusic)
            return isMusic
        } catch {
            Logger.info("MusicValidator: no answer from ListenBrainz (\(error)), keeping \(artist) - \(track)", log: Logger.playback)
            return true
        }
    }

    private func wasScrobbledBefore(artist: String, track: String) async -> Bool {
        let listen = await MainActor.run {
            ListenStore.shared.findListen(artist: artist, track: track)
        }
        return listen?.syncedServices.isEmpty == false
    }

    // MARK: - Title Cleaning

    /// Strip common YouTube suffixes that prevent ListenBrainz matches.
    private func cleanTitle(_ title: String) -> String {
        var cleaned = title

        // Remove patterns like "(Official Video)", "(Lyric Video)", "(Audio)", etc.
        let patterns = [
            #"\s*\(Official\s*(Music\s*)?Video\)"#,
            #"\s*\(Official\s*Audio\)"#,
            #"\s*\(Lyric\s*Video\)"#,
            #"\s*\(Lyrics?\)"#,
            #"\s*\(Audio\)"#,
            #"\s*\(Visuali[sz]er\)"#,
            #"\s*\[Official\s*(Music\s*)?Video\]"#,
            #"\s*\[Official\s*Audio\]"#,
            #"\s*\|\s*Official\s*(Music\s*)?Video"#,
            #"\s*-\s*Official\s*(Music\s*)?Video"#,
        ]

        for pattern in patterns {
            cleaned = cleaned.replacingOccurrences(
                of: pattern,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Cache Helpers

    private func cacheKey(artist: String, track: String) -> String {
        "\(artist.lowercased())|\(track.lowercased())"
    }

    private func cacheResult(key: String, isMusic: Bool) {
        if cache.count >= maxCacheSize {
            // Evict oldest half (simple approach)
            let keysToRemove = Array(cache.keys.prefix(maxCacheSize / 2))
            for k in keysToRemove { cache.removeValue(forKey: k) }
        }
        cache[key] = isMusic
    }
}
