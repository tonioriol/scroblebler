import Foundation
import AppKit

/// Plays songs from the history, in Apple Music or Spotify
@MainActor
enum HistoryPlay {
    enum PlaybackError: Error {
        case trackNotFound
        case musicNotRunning
        case playerNotInstalled
        case scriptExecutionFailed(String)
    }
    
    enum Outcome {
        case playing
        case searching  // The player opened with the song searched
    }

    private static let appleMusic = "com.apple.Music"

    static func play(_ listen: Listen) async throws -> Outcome {
        if try await player(for: listen) == SpotifyPlayer.bundleIdentifier {
            return try await SpotifyPlayer.play(listen)
        }
        try playInAppleMusic(artist: listen.artist, track: listen.track)
        return .playing
    }

    /// The app the song was played in. When that is unknown or can't be told what to play,
    /// whichever of Apple Music and Spotify was used last.
    static func player(for listen: Listen) async throws -> String {
        let players = [appleMusic, SpotifyPlayer.bundleIdentifier]
        for app in [listen.sourceBundle, ListenStore.shared.currentListen?.sourceBundle] {
            if let app, players.contains(app) { return app }
        }
        return try await ListenStore.shared.lastSource(among: players) ?? appleMusic
    }

    private static func playInAppleMusic(artist: String, track: String) throws {
        Logger.info("🎵 MusicPlayer: Searching for track='\(track)' artist='\(artist)'", log: Logger.playback)
        
        // Escape single quotes in artist and track names for AppleScript
        let escapedArtist = artist.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedTrack = track.replacingOccurrences(of: "\"", with: "\\\"")
        
        let script = """
        tell application "Music"
            set trackName to "\(escapedTrack)"
            set artistName to "\(escapedArtist)"
            
            -- First try exact match (fast path)
            set exactResults to (every track whose name is trackName and artist is artistName)
            if (count of exactResults) > 0 then
                play (item 1 of exactResults)
                return "SUCCESS"
            end if
            
            -- Get significant words from track name for fuzzy matching
            set trackWords to words of trackName
            set significantWords to {}
            repeat with w in trackWords
                if length of (w as text) > 2 then -- Skip short words like "a", "of", "the"
                    set end of significantWords to (w as text)
                end if
            end repeat
            
            -- Search by artist with fuzzy name matching
            set artistTracks to (every track whose artist is artistName)
            repeat with aTrack in artistTracks
                set aTrackName to name of aTrack as text
                set matchCount to 0
                
                -- Count how many significant words match
                repeat with w in significantWords
                    if aTrackName contains w then
                        set matchCount to matchCount + 1
                    end if
                end repeat
                
                -- If most words match, it's probably the right track
                if matchCount ≥ (count of significantWords) * 0.7 then
                    play aTrack
                    return "SUCCESS"
                end if
            end repeat
            
            return "NOT_FOUND"
        end tell
        """
        
        if try run(script) == "NOT_FOUND" {
            throw PlaybackError.trackNotFound
        }

        Logger.info("✅ Playing track from Apple Music: \(artist) - \(track)", log: Logger.playback)
    }

    /// Runs an AppleScript and returns its answer
    static func run(_ script: String) throws -> String {
        var error: NSDictionary?
        guard let scriptObject = NSAppleScript(source: script) else {
            throw PlaybackError.scriptExecutionFailed("Failed to create AppleScript")
        }
        
        let result = scriptObject.executeAndReturnError(&error)
        
        if let error = error {
            let errorMessage = error["NSAppleScriptErrorMessage"] as? String ?? "Unknown error"
            Logger.error("AppleScript error: \(errorMessage)", log: Logger.playback)
            
            if errorMessage.contains("Music") && errorMessage.contains("not running") {
                throw PlaybackError.musicNotRunning
            }
            throw PlaybackError.scriptExecutionFailed(errorMessage)
        }
        
        return result.stringValue ?? ""
    }
}
