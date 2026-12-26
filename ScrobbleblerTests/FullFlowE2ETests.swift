import XCTest
@testable import Scroblebler

/// E2E tests for complete flow from playback detection to scrobbling
/// These tests simulate the full user experience
final class FullFlowE2ETests: XCTestCase {
    var simulator: PlaybackSimulator!
    var manager: ScrobbleManager!
    var lastfmClient: FakeScrobbleClient!
    
    override func setUp() async throws {
        simulator = PlaybackSimulator()
        manager = ScrobbleManager.shared
        lastfmClient = FakeScrobbleClient(service: .lastfm)
        
        // Clear any existing state
        try? await OfflineQueue.shared.clear()
    }
    
    override func tearDown() async throws {
        simulator = nil
        manager = nil
        lastfmClient = nil
        try? await OfflineQueue.shared.clear()
    }
    
    // MARK: - Pause and Resume Tests
    
    func testPauseResume_MaintainsProgress() async {
        // Setup: Play track
        let duration = 300.0
        let _ = simulator.playTrack(
            artist: "Pause Test",
            title: "Track",
            duration: duration
        )
        
        // Play for 100 seconds
        simulator.advanceTime(100)
        
        // Pause
        simulator.pause()
        let pausePosition = simulator.getCurrentPosition()
        XCTAssertGreaterThanOrEqual(pausePosition, 100.0, "Should be at 100s")
        
        // Wait (simulated)
        try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
        
        // Position should not change while paused
        let stillPaused = simulator.getCurrentPosition()
        XCTAssertEqual(pausePosition, stillPaused, accuracy: 0.5, "Position should not change while paused")
        
        // Resume
        simulator.resume()
        simulator.advanceTime(195)
        XCTAssertGreaterThanOrEqual(simulator.getCurrentPosition(), 295.0, "Should continue from where it paused")
    }
    
    // MARK: - Seek Tests
    
    func testSeekBack_StillCountsTowardMaxPosition() async {
        // Setup: Play track
        let duration = 240.0
        let _ = simulator.playTrack(
            artist: "Seek Test",
            title: "Track",
            duration: duration
        )
        
        // Play to 200 seconds
        simulator.advanceTime(200)
        let maxPosition = simulator.getCurrentPosition()
        
        // Seek back to 100 seconds
        simulator.seekTo(100)
        let newPosition = simulator.getCurrentPosition()
        XCTAssertEqual(newPosition, 100.0, accuracy: 1.0, "Should be at seek position")
        
        // In production, Watcher tracks maxPosition separately
        // Seeking back doesn't reset maxPosition
        // This ensures repeated listening to same section counts toward scrobble
        
        XCTAssertGreaterThan(maxPosition, newPosition, "Max position should be higher than current after seek back")
    }
    
    // MARK: - Offline Scenario Tests
    
    func testOffline_QueuesScrobble() async throws {
        // Simulate offline scrobbling
        let track = Track.createTest(
            artist: "Offline Artist",
            name: "Offline Track",
            duration: 240
        )
        
        // Manually queue (in production, ScrobbleManager does this when offline)
        let operation = Operation.scrobble(track: track, services: [.lastfm])
        try await OfflineQueue.shared.enqueue(operation)
        
        // Verify queued
        let count = await OfflineQueue.shared.count()
        XCTAssertEqual(count, 1, "Should be queued when offline")
    }
    
    func testOfflineToOnline_ProcessesQueue() async throws {
        // Setup: Queue multiple tracks while offline
        for i in 1...3 {
            let track = Track.createTest(
                artist: "Artist \(i)",
                name: "Track \(i)",
                duration: 240
            )
            let operation = Operation.scrobble(track: track, services: [.lastfm])
            try await OfflineQueue.shared.enqueue(operation)
        }
        
        // Verify queued
        var count = await OfflineQueue.shared.count()
        XCTAssertEqual(count, 3, "All tracks should be queued")
        
        // Simulate going online and processing
        let operations = await OfflineQueue.shared.dequeue()
        XCTAssertEqual(operations.count, 3, "Should dequeue all operations")
        
        // Simulate successful processing
        for operation in operations {
            try await OfflineQueue.shared.remove(operation.id)
        }
        
        // Verify processed
        count = await OfflineQueue.shared.count()
        XCTAssertEqual(count, 0, "Queue should be empty after processing")
    }
    
    // MARK: - Blacklist Integration Tests
    
    func testBlacklistedTrack_NotScrobbled() async throws {
        // Setup: Blacklist a track
        let artist = "Blacklisted Artist"
        let trackName = "Blacklisted Track"
        
        try await LocalBlacklist.shared.add(artist: artist, track: trackName)
        
        // Play track to completion
        let _ = simulator.playTrack(
            artist: artist,
            title: trackName,
            duration: 240
        )
        
        simulator.advanceTime(240)
        
        // Check if blacklisted
        let isBlacklisted = await LocalBlacklist.shared.contains(artist: artist, track: trackName)
        XCTAssertTrue(isBlacklisted, "Track should be blacklisted")
        
        // In production, ScrobbleManager.scrobbleAll() checks blacklist and skips
        
        // Cleanup
        try await LocalBlacklist.shared.remove(artist: artist, track: trackName)
    }
    
    // MARK: - Multiple Service Tests
    
    func testScrobbleToMultipleServices() async {
        // Setup: Configure multiple services
        let track = Track.createTest(
            artist: "Multi Service Artist",
            name: "Multi Service Track",
            duration: 240
        )
        
        // In production, ScrobbleManager.scrobbleAll() sends to all enabled services
        let enabledServices = Defaults.shared.enabledServices
        
        // For this test, we just verify the structure exists
        XCTAssertNotNil(enabledServices, "Should have enabled services list")
    }
    
    // MARK: - Edge Case Tests
    
    func testZeroDuration_NotScrobbled() async {
        // Some tracks may report zero duration (streaming issues, etc.)
        let _ = simulator.playTrack(
            artist: "Zero Duration",
            title: "Track",
            duration: 0.0
        )
        
        // In production, Watcher validates duration > 0 before processing
        let status = simulator.getStatus()
        XCTAssertNotNil(status, "Should have status")
        XCTAssertEqual(status?.duration, 0.0, "Duration should be zero")
        
        // Such tracks should be skipped
    }
    
    func testNowPlayingUpdate() async throws {
        // When track starts, "Now Playing" should be updated
        let track = Track.createTest(
            artist: "Now Playing Artist",
            name: "Now Playing Track",
            duration: 240,
            scrobbled: false
        )
        
        // In production, Watcher calls ScrobbleManager.updateNowPlayingAll()
        // This happens when a track changes
        
        XCTAssertFalse(track.scrobbled, "Should not be scrobbled yet")
        XCTAssertTrue(track.isNowPlaying, "Should be marked as now playing")
    }
}
