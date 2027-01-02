import AppKit

/// Plays songs in Spotify, which starts a song only by its own address ("spotify:track:…")
@MainActor
enum SpotifyPlayer {
    static let bundleIdentifier = "com.spotify.client"

    /// Addresses of the songs Spotify announced since launch, by album and title
    private static var announced: [String: String] = [:]

    /// Spotify announces every song it plays, with its address
    static func listenForSongs() {
        let name = Notification.Name("com.spotify.client.PlaybackStateChanged")
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { notification in
            let song = notification.userInfo ?? [:]
            Task { @MainActor in remember(song) }
        }
    }

    static func remember(_ song: [AnyHashable: Any]) {
        guard let address = song["Track ID"] as? String, address.hasPrefix("spotify:track:"),
              let album = song["Album"] as? String,
              let title = song["Name"] as? String else { return }
        announced[key(album: album, title: title)] = address
    }

    static func announcedAddress(for listen: Listen) -> String? {
        guard listen.sourceBundle == bundleIdentifier else { return nil }
        return announced[key(album: listen.album, title: listen.track)]
    }

    private static func key(album: String, title: String) -> String {
        "\(album)\t\(title)".lowercased()
    }

    /// Plays the song, or opens Spotify with it searched when its address is unknown
    static func play(_ listen: Listen) async throws -> HistoryPlay.Outcome {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil else {
            throw HistoryPlay.PlaybackError.playerNotInstalled
        }

        var address = listen.spotifyAddress
        if address == nil {
            address = try? await lookUpAddress(for: listen)
        }

        guard let address else {
            let query = "\(listen.artist) \(listen.track)".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            Logger.info("Not found in Spotify, searching: \(listen.artist) - \(listen.track)", log: Logger.playback)
            NSWorkspace.shared.open(URL(string: "spotify:search:\(query)")!)
            return .searching
        }

        _ = try await HistoryPlay.run("""
        tell application id "\(bundleIdentifier)" to play track "\(address)"
        """)
        return .playing
    }

    /// Asks ListenBrainz for the song's address in Spotify. No account needed.
    static func lookUpAddress(for listen: Listen) async throws -> String? {
        var request = URLRequest(url: URL(string: "https://labs.api.listenbrainz.org/spotify-id-from-metadata/json")!, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode([
            ["artist_name": listen.artist, "release_name": listen.album, "track_name": listen.track]
        ])

        let (data, _) = try await URLSession.shared.loggedData(for: request)
        return try JSONDecoder().decode([SpotifyMatch].self, from: data)
            .first?.spotify_track_ids.first { $0.range(of: "^[A-Za-z0-9]+$", options: .regularExpression) != nil }
            .map { "spotify:track:\($0)" }
    }
}

private struct SpotifyMatch: Decodable {
    let spotify_track_ids: [String]
}
