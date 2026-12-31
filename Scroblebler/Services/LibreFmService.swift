import Foundation

/// Libre.fm service implementation
class LibreFmService: Service {
    let client: ScrobbleClient
    
    init(client: ScrobbleClient) {
        self.client = client
    }
    
    func buildURLs(for track: Track) -> (artistURL: URL, albumURL: URL, trackURL: URL) {
        let encodedArtist = track.artist.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? track.artist
        let encodedAlbum = track.album.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? track.album
        let encodedTrack = track.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? track.name
        
        return (
            artistURL: URL(string: "https://libre.fm/music/\(encodedArtist)")!,
            albumURL: URL(string: "https://libre.fm/music/\(encodedArtist)/\(encodedAlbum)")!,
            trackURL: URL(string: "https://libre.fm/music/\(encodedArtist)/_/\(encodedTrack)")!
        )
    }
}
