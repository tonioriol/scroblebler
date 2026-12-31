import Foundation
import SwiftUI
import CryptoKit

class LastFmClient: ObservableObject, ScrobbleClient {
    enum Error: Swift.Error {
        case httpError(Int)
        case unexpectedResponse
        case invalidResponseType
        case responseMissingKey(String)
        case apiError(Int, String)
        case scrobbleIgnored(String)
    }

    private let apiKey = "22a3fbbb7d1a1d6a16998ae02556dad2"
    private let sharedSecret = "d79bc2a00d765e408b3ee33fd713f528"

    var baseURL: URL { URL(string: "https://ws.audioscrobbler.com/2.0/")! }
    var authURL: String { "https://www.last.fm/api/auth/" }
    var userURL: String { "https://www.last.fm/user/" }
    var linkColor: Color { Color(hue: 0, saturation: 0.70, brightness: 0.75) }

    // Stored credentials (set during authentication)
    private var username: String?
    private var sessionKey: String?

    // Web client for operations that require web session
    private var webClient: LastFmWebClient?

    // URL building helpers
    private func artistURL(artist: String, mbid: String?) -> URL {
        let encoded = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        return URL(string: "https://www.last.fm/music/\(encoded)")!
    }

    private func albumURL(artist: String, album: String, mbid: String?) -> URL {
        let encodedArtist = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedAlbum = album.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        return URL(string: "https://www.last.fm/music/\(encodedArtist)/\(encodedAlbum)")!
    }

    private func trackURL(artist: String, track: String, mbid: String?) -> URL {
        let encodedArtist = artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedTrack = track.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        return URL(string: "https://www.last.fm/music/\(encodedArtist)/_/\(encodedTrack)")!
    }

    // MARK: - Authentication

    func authenticate() async throws -> (token: String, authURL: URL) {
        let data = try await executeRequest(method: "auth.gettoken")
        let json: [String: String] = try parseJSON(data)
        guard let token = json["token"] else {
            throw Error.responseMissingKey("token")
        }

        var url = URLComponents(string: authURL)!
        url.queryItems = [
            URLQueryItem(name: "api_key", value: apiKey),
            URLQueryItem(name: "token", value: token)
        ]
        return (token, url.url!)
    }

    func completeAuthentication(token: String) async throws -> (username: String, sessionKey: String, profileUrl: String?, isSubscriber: Bool) {
        let data = try await executeRequest(method: "auth.getSession", args: ["token": token])
        let result = try JSONDecoder().decode(AuthResponse.self, from: data)

        // Store credentials
        self.username = result.session.name
        self.sessionKey = result.session.key

        // Build the profile URL instead of calling user.getInfo: Last.fm refuses that call
        // for API keys without Pro, and Libre.fm's answer lacks fields Last.fm sends.
        return (result.session.name, result.session.key, userURL + result.session.name, result.session.subscriber == 1)
    }

    // Restore credentials (called when app restarts)
    func setCredentials(username: String, sessionKey: String) {
        self.username = username
        self.sessionKey = sessionKey
        Logger.info("✅ Last.fm credentials set: username=\(username)", log: Logger.authentication)
    }

    // MARK: - Scrobbling

    func updateNowPlaying(track: Track) async throws {
        guard let sessionKey = self.sessionKey else {
            throw Error.apiError(9, "Not authenticated")
        }

        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !artist.isEmpty, !name.isEmpty else {
            Logger.debug("Last.fm updateNowPlaying skipped (missing artist/track)", log: Logger.scrobbling)
            return
        }

        _ = try await executeRequest(method: "track.updateNowPlaying", args: [
            "artist": artist,
            "track": name,
            "album": album,
            "duration": String(format: "%.0f", track.length),
            "sk": sessionKey
        ])
    }

    func scrobble(track: Track) async throws {
        guard let sessionKey = self.sessionKey else {
            throw Error.apiError(9, "Not authenticated")
        }

        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !artist.isEmpty, !name.isEmpty else {
            Logger.debug("Last.fm scrobble skipped (missing artist/track)", log: Logger.scrobbling)
            return
        }

        // Build args - only include duration if > 0 (Last.fm rejects 0 duration)
        var args: [String: String] = [
            "artist": artist,
            "track": name,
            "album": album,
            "timestamp": String(format: "%d", track.startedAt),
            "sk": sessionKey
        ]

        // Only include duration if we have it (Last.fm ignores scrobbles with 0 duration)
        if track.length > 0 {
            args["duration"] = String(format: "%.0f", track.length)
        }

        Logger.debug("Last.fm scrobbling: '\(track.artist) - \(track.name)' (timestamp: \(track.startedAt))", log: Logger.scrobbling)

        let responseData = try await executeRequest(method: "track.scrobble", args: args)

        if let reason = Self.ignoredReason(in: responseData) {
            Logger.error(reason, log: Logger.scrobbling)
            throw Error.scrobbleIgnored(reason)
        }
    }

    /// Last.fm answers "ok" even when it drops a scrobble (old timestamp, filtered artist, daily
    /// limit); the scrobble's ignoredMessage then has a code other than 0.
    static func ignoredReason(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scrobbles = json["scrobbles"] as? [String: Any] else { return nil }
        let scrobble = (scrobbles["scrobble"] as? [[String: Any]])?.first ?? scrobbles["scrobble"] as? [String: Any]
        guard let message = scrobble?["ignoredMessage"] as? [String: Any],
              let code = message["code"] as? String, code != "0" else { return nil }
        let text = (message["#text"] as? String) ?? ""
        return "Last.fm ignored the scrobble (code \(code)\(text.isEmpty ? "" : ": \(text)"))"
    }

    func updateLove(artist: String, track: String, loved: Bool) async throws {
        guard let sessionKey = self.sessionKey else {
            throw Error.apiError(9, "Not authenticated")
        }

        let method = loved ? "track.love" : "track.unlove"
        do {
            _ = try await executeRequest(method: method, args: [
                "artist": artist,
                "track": track,
                "sk": sessionKey
            ])
            Logger.info("Last.fm love status updated: \(method)", log: Logger.scrobbling)
        } catch {
            Logger.error("Failed to update love status on Last.fm: \(error)", log: Logger.scrobbling)
            throw error
        }
    }

    func deleteScrobble(identifier: ScrobbleIdentifier) async throws {
        guard let sessionKey = self.sessionKey else {
            throw Error.apiError(9, "Not authenticated")
        }

        guard let timestamp = identifier.timestamp else {
            throw Error.apiError(6, "Missing timestamp for scrobble deletion")
        }

        // library.removeScrobble API is deprecated — use web client directly
        guard let webClient = webClient, webClient.isAuthenticated,
              let username = self.username else {
            Logger.error("Web client not available for deletion (not yet authenticated?)", log: Logger.scrobbling)
            throw Error.apiError(29, "Scroblebler isn't logged in to Last.fm's website, so it can't delete plays there. Click the key next to your Last.fm account in the settings.")
        }

        Logger.debug("Deleting scrobble via web client: \(identifier.artist) - \(identifier.track)", log: Logger.scrobbling)
        try await webClient.deleteScrobble(
            username: username,
            artist: identifier.artist,
            track: identifier.track,
            timestamp: timestamp
        )
        Logger.info("Deleted scrobble via web client: \(identifier.artist) - \(identifier.track)", log: Logger.scrobbling)
    }

    // MARK: - Web Client Management

    /// Initialize and authenticate web client for operations requiring web session
    /// Note: This requires username and password which are not available from API session
    func authenticateWebClient(username: String, password: String) async throws {
        let client = LastFmWebClient(username: username)
        try await client.authenticate(username: username, password: password)
        self.webClient = client
        self.username = username
        Logger.info("Last.fm web client authenticated for user: \(username)", log: Logger.authentication)
    }

    /// Set web client credentials manually (for testing or when obtained from browser)
    func setWebClientCredentials(username: String, csrfToken: String, sessionId: String) {
        let client = LastFmWebClient(username: username)
        client.setCredentials(csrfToken: csrfToken, sessionId: sessionId)
        self.webClient = client
        Logger.info("Last.fm web client credentials set for user: \(username)", log: Logger.authentication)
    }

    // MARK: - Profile Data

    func getRecentTracks(limit: Int, page: Int) async throws -> [Track] {
        guard let username = self.username else {
            Logger.error("❌ Last.fm getRecentTracks - NO USERNAME (not authenticated)", log: Logger.api)
            throw Error.apiError(9, "Not authenticated")
        }

        Logger.info("📄 Last.fm getRecentTracks - user: \(username), limit: \(limit), page: \(page)", log: Logger.api)

        let data = try await executeRequestWithRetry(method: "user.getRecentTracks", args: [
            "user": username,
            "limit": String(limit),
            "page": String(page)
        ])

        // Log raw response for debugging
        if let jsonString = String(data: data, encoding: .utf8) {
            Logger.debug("Last.fm raw response (first 500 chars): \(String(jsonString.prefix(500)))", log: Logger.api)
        }

        // Check for API error response before decoding
        if let errorResponse = try? JSONDecoder().decode(APIErrorResponse.self, from: data) {
            Logger.error("Last.fm API error: [\(errorResponse.error)] \(errorResponse.message)", log: Logger.api)
            throw Error.apiError(errorResponse.error, errorResponse.message)
        }

        // Libre.fm answers a page past the end of the history with its own error shape and code 7.
        if page > 1, let end = try? JSONDecoder().decode(LibreFmErrorResponse.self, from: data), end.error.code == "7" {
            return []
        }

        let response: RecentTracksResponse
        do {
            response = try JSONDecoder().decode(RecentTracksResponse.self, from: data)
        } catch {
            Logger.error("❌ Last.fm JSON decoding failed: \(error)", log: Logger.api)
            Logger.error("❌ This usually means the API returned an unexpected structure", log: Logger.api)
            throw error
        }
        let baseTracks = response.recenttracks.track.filter { $0.attr?.nowplaying != "true" }.map { $0.toDomain(client: self) }
        Logger.debug("Last.fm decoded \(baseTracks.count) tracks", log: Logger.api)

        // Avoid hitting Last.fm rate limits during history backfill.
        // Backfill calls request many pages with large limits (e.g. 50). Enriching each item via
        // `track.getInfo` would multiply requests and easily trigger API error 29.
        //
        // We therefore only enrich *the first page* with a *small limit* (the visible UI page).
        guard self.sessionKey != nil, page == 1, limit <= 20 else {
            return baseTracks
        }

        // Enrich visible items with loved + playcount.
        // Keep this sequential to stay within rate limits.
        var tracksCopy = baseTracks
        for index in tracksCopy.indices {
            let (loved, count) = try await getTrackInfo(artist: tracksCopy[index].artist, track: tracksCopy[index].name)
            tracksCopy[index].loved = loved
            if let count {
                tracksCopy[index].playcount = count
            }
        }

        return tracksCopy
    }

    func getRecentTracksByTimeRange(minTs: Int?, maxTs: Int?, limit: Int) async throws -> [Track]? {
        guard let username = self.username else {
            throw Error.apiError(9, "Not authenticated")
        }

        Logger.debug("Last.fm getRecentTracksByTimeRange - minTs: \(minTs ?? 0), maxTs: \(maxTs ?? 0), limit: \(limit)", log: Logger.api)

        // Last.fm supports 'from' and 'to' timestamp parameters
        var args: [String: String] = [
            "user": username,
            "limit": String(limit)
        ]

        if let minTs = minTs {
            args["from"] = String(minTs)
        }
        if let maxTs = maxTs {
            args["to"] = String(maxTs)
        }

        do {
            let data = try await executeRequestWithRetry(method: "user.getRecentTracks", args: args)

            let response = try JSONDecoder().decode(RecentTracksResponse.self, from: data)
            let tracks = response.recenttracks.track.filter { $0.attr?.nowplaying != "true" }.map { $0.toDomain(client: self) }

            Logger.info("Last.fm fetched \(tracks.count) tracks using timestamp range", log: Logger.api)

            return tracks
        } catch {
            Logger.error("Last.fm timestamp query failed: \(error)", log: Logger.api)
            return nil  // Return nil to trigger fallback to page-based
        }
    }

    func getUserStats() async throws -> UserStats? {
        guard let username = self.username else {
            throw Error.apiError(9, "Not authenticated")
        }

        let data = try await executeRequest(method: "user.getInfo", args: ["user": username])
        let response = try JSONDecoder().decode(UserInfoResponse.self, from: data)
        return response.user.toDomain()
    }

    func getTopArtists(period: String, limit: Int) async throws -> [TopArtist] {
        guard let username = self.username else {
            throw Error.apiError(9, "Not authenticated")
        }

        let data = try await executeRequest(method: "user.getTopArtists", args: [
            "user": username,
            "period": period,
            "limit": String(limit)
        ])
        let response = try JSONDecoder().decode(TopArtistsResponse.self, from: data)
        return response.topartists.artist.map { $0.toDomain() }
    }

    func getTopAlbums(period: String, limit: Int) async throws -> [TopAlbum] {
        guard let username = self.username else {
            throw Error.apiError(9, "Not authenticated")
        }

        let data = try await executeRequest(method: "user.getTopAlbums", args: [
            "user": username,
            "period": period,
            "limit": String(limit)
        ])
        let response = try JSONDecoder().decode(TopAlbumsResponse.self, from: data)
        return response.topalbums.album.map { $0.toDomain() }
    }

    func getTopTracks(period: String, limit: Int) async throws -> [TopTrack] {
        guard let username = self.username else {
            throw Error.apiError(9, "Not authenticated")
        }

        let data = try await executeRequest(method: "user.getTopTracks", args: [
            "user": username,
            "period": period,
            "limit": String(limit)
        ])
        let response = try JSONDecoder().decode(TopTracksResponse.self, from: data)
        return response.toptracks.track.map { $0.toDomain() }
    }

    func getTrackInfo(artist: String, track: String) async throws -> (loved: Bool, playcount: Int?) {
        guard let sessionKey = self.sessionKey else {
            return (false, nil)
        }

        let data = try await executeRequestWithRetry(method: "track.getInfo", args: [
            "artist": artist,
            "track": track,
            "sk": sessionKey
        ])

        // Check for API error response first
        if let errorResponse = try? JSONDecoder().decode(APIErrorResponse.self, from: data) {
            Logger.debug("track.getInfo error [\(errorResponse.error)]: \(errorResponse.message) for '\(artist) - \(track)'", log: Logger.api)
            // Return default values instead of throwing - track might not exist
            return (false, nil)
        }

        do {
            let response = try JSONDecoder().decode(TrackInfoResponse.self, from: data)
            let loved = response.track.userloved == "1"
            let playcount = response.track.userplaycount.flatMap { Int($0) }
            return (loved, playcount)
        } catch {
            Logger.debug("Failed to decode track.getInfo for '\(artist) - \(track)': \(error)", log: Logger.api)
            return (false, nil)
        }
    }

    func getUserImage(username: String) async throws -> Data? {
        let data = try await executeRequest(method: "user.getInfo", args: ["user": username])
        let response = try JSONDecoder().decode(UserInfoResponse.self, from: data)

        guard let imageUrl = response.user.image?.last(where: { !$0.text.isEmpty })?.text,
              let url = URL(string: imageUrl) else {
            return nil
        }

        let (imageData, _) = try await URLSession.shared.loggedData(from: url)
        return imageData
    }

    // MARK: - Network

    private func prepareCall(method: String, args: [String: String]) -> [String: String] {
        var args = args
        args["method"] = method
        args["api_key"] = apiKey
        args["format"] = "json"

        let signatureBase = args.keys
            .filter { $0 != "format" }
            .sorted()
            .map { "\($0)\(args[$0]!)" }
            .joined()

        let signatureString = "\(signatureBase)\(sharedSecret)"
        let digest = Insecure.MD5.hash(data: signatureString.data(using: .utf8) ?? Data())
            .map { String(format: "%02hhx", $0) }
            .joined()
        args["api_sig"] = digest

        return args
    }

    private func executeRequest(method: String, args: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: baseURL)
        request.httpMethod = "POST"
        request.setValue("appleMusicScroblebler/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let preparedArgs = prepareCall(method: method, args: args)
        let loggable = args.filter { !["sk", "token"].contains($0.key) }
        Logger.debug("\(baseURL.host ?? "") call: method=\(method), args=\(loggable)", log: Logger.network)

        var formComponents = URLComponents()
        formComponents.queryItems = preparedArgs.map {
            URLQueryItem(name: $0, value: Self.escape($1))
        }
        request.httpBody = formComponents.query?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.loggedData(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw Error.unexpectedResponse
        }

        // Libre.fm sends API errors with HTTP 200, Last.fm with 4xx.
        if let apiError = try? JSONDecoder().decode(APIErrorResponse.self, from: data) {
            throw Error.apiError(apiError.error, apiError.message)
        }
        if httpResponse.statusCode >= 400 {
            throw Error.httpError(httpResponse.statusCode)
        }

        return data
    }

    private func executeRequestWithRetry(method: String, args: [String: String] = [:], maxRetries: Int = 3) async throws -> Data {
        return try await NetworkClient.executeWithRetry(maxRetries: maxRetries, shouldRetry: { error in
            // Retry on known Last.fm rate limiting errors.
            if case Error.apiError(8, _) = error { return true }
            if case Error.apiError(29, _) = error { return true }
            return false
        }) {
            try await self.executeRequest(method: method, args: args)
        }
    }

    private func parseJSON<T>(_ data: Data) throws -> T {
        guard let result = try JSONSerialization.jsonObject(with: data) as? T else {
            throw Error.invalidResponseType
        }
        return result
    }

    static func escape(_ str: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(" ")
        allowed.remove("+")
        allowed.remove("/")
        allowed.remove("?")
        allowed.remove("&")

        return str.addingPercentEncoding(withAllowedCharacters: allowed)!
            .replacingOccurrences(of: " ", with: "+")
    }
}

extension LastFmClient.Error: LocalizedError {
    var errorDescription: String? {
        switch self {
        // Last.fm's own message is about the API key owner, which users could take for themselves.
        case .apiError(33, _): return "Last.fm now limits this feature to apps with a Pro subscription."
        case .apiError(_, let message): return message
        case .scrobbleIgnored(let reason): return reason
        case .httpError(let status): return "The server answered with HTTP \(status)."
        default: return "The server sent an unexpected response."
        }
    }
}

extension LastFmClient.Error: ServiceError {
    /// Codes from https://www.last.fm/api/errorcodes: backend failed, offline, temporary error, rate limit.
    var isOutage: Bool {
        switch self {
        case .apiError(let code, _): return [8, 11, 16, 29].contains(code)
        case .httpError(let status): return status == 429 || status >= 500
        default: return false
        }
    }
}

// MARK: - API Response Types

private extension LastFmClient {
    struct APIErrorResponse: Decodable {
        let error: Int
        let message: String
    }

    struct LibreFmErrorResponse: Decodable {
        let error: Details
        struct Details: Decodable {
            let code: String
        }
    }

    struct AuthResponse: Decodable {
        let session: Session
        struct Session: Decodable {
            let name: String
            let key: String
            let subscriber: Int
        }
    }

    struct UserInfoResponse: Decodable {
        let user: User
        struct User: Decodable {
            let url: String
            let playcount: String
            let artist_count: String
            let track_count: String?
            let album_count: String?
            let registered: Registered
            let country: String?
            let realname: String?
            let gender: String?
            let age: String?
            let playlists: String?
            let image: [Image]?

            struct Registered: Decodable {
                let unixtime: String
            }

            struct Image: Decodable {
                let text: String
                enum CodingKeys: String, CodingKey { case text = "#text" }
            }

            func toDomain() -> UserStats {
                let timestamp = Int(registered.unixtime) ?? 0
                let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
                let formatter = DateFormatter()
                formatter.dateStyle = .medium

                return UserStats(
                    playcount: Int(playcount) ?? 0,
                    artistCount: Int(artist_count) ?? 0,
                    trackCount: Int(track_count ?? "0") ?? 0,
                    albumCount: Int(album_count ?? "0") ?? 0,
                    lovedCount: Int(track_count ?? "0") ?? 0,
                    registered: formatter.string(from: date),
                    country: country,
                    realname: realname,
                    gender: gender,
                    age: age?.isEmpty == false ? age : nil,
                    playlistCount: playlists.flatMap { Int($0) }
                )
            }
        }
    }

    struct RecentTracksResponse: Decodable {
        let recenttracks: RecentTracks
        struct RecentTracks: Decodable {
            let track: [LastFmTrack]

            // Last.fm returns either an array or a single object depending on the result size.
            // Example: { "track": { ... } } vs { "track": [ { ... }, ... ] }
            enum CodingKeys: String, CodingKey {
                case track
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                if let many = try? container.decode([LastFmTrack].self, forKey: .track) {
                    self.track = many
                    return
                }
                let single = try container.decode(LastFmTrack.self, forKey: .track)
                self.track = [single]
            }
        }
        struct LastFmTrack: Decodable {
            let name: String
            let artist: TextContainer
            let album: TextContainer
            let date: Date?
            let loved: String?
            let image: [Image]?
            let attr: Attr?

            struct TextContainer: Decodable {
                let text: String
                enum CodingKeys: String, CodingKey { case text = "#text" }
            }
            struct Date: Decodable { let uts: String }
            struct Image: Decodable {
                let text: String
                enum CodingKeys: String, CodingKey { case text = "#text" }
            }
            struct Attr: Decodable { let nowplaying: String }

            enum CodingKeys: String, CodingKey {
                case name, artist, album, date, loved, image, attr = "@attr"
            }

            func toDomain(client: LastFmClient) -> Track {
                let artistName = artist.text
                let albumName = album.text
                let trackName = name

                let dateInt = date.flatMap { Int($0.uts) } ?? 0

                return Track(
                    id: UUID(),
                    artist: artistName,
                    album: albumName,
                    name: trackName,
                    timestamp: dateInt,
                    duration: 0,
                    sourceService: .lastfm,
                    loved: loved == "1",
                    playcount: 1,
                    scrobbled: true,
                    blacklisted: false,
                    serviceInfo: [
                        .lastfm: ServiceTrackData.lastfm(timestamp: dateInt)
                    ],
                    artwork: nil,
                    imageUrl: image?.last(where: { !$0.text.isEmpty })?.text
                )
            }
        }
    }

    struct TopArtistsResponse: Decodable {
        let topartists: TopArtists
        struct TopArtists: Decodable {
            let artist: [Artist]
        }
        struct Artist: Decodable {
            let name: String
            let playcount: String
            let image: [Image]?
            struct Image: Decodable {
                let text: String
                enum CodingKeys: String, CodingKey { case text = "#text" }
            }
            func toDomain() -> TopArtist {
                TopArtist(
                    name: name,
                    playcount: Int(playcount) ?? 0,
                    imageUrl: image?.last(where: { !$0.text.isEmpty })?.text
                )
            }
        }
    }

    struct TopAlbumsResponse: Decodable {
        let topalbums: TopAlbums
        struct TopAlbums: Decodable {
            let album: [Album]
        }
        struct Album: Decodable {
            let name: String
            let artist: Artist
            let playcount: String
            let image: [Image]?
            struct Artist: Decodable { let name: String }
            struct Image: Decodable {
                let text: String
                enum CodingKeys: String, CodingKey { case text = "#text" }
            }
            func toDomain() -> TopAlbum {
                TopAlbum(
                    artist: artist.name,
                    name: name,
                    playcount: Int(playcount) ?? 0,
                    imageUrl: image?.last(where: { !$0.text.isEmpty })?.text
                )
            }
        }
    }

    struct TopTracksResponse: Decodable {
        let toptracks: TopTracks
        struct TopTracks: Decodable {
            let track: [Track]
        }
        struct Track: Decodable {
            let name: String
            let artist: Artist
            let playcount: String
            struct Artist: Decodable { let name: String }
            func toDomain() -> TopTrack {
                TopTrack(
                    artist: artist.name,
                    name: name,
                    playcount: Int(playcount) ?? 0,
                    imageUrl: nil
                )
            }
        }
    }

    struct TrackInfoResponse: Decodable {
        let track: Track
        struct Track: Decodable {
            let userplaycount: String?
            let userloved: String?
        }
    }
}
