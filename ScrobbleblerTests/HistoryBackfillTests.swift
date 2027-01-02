import SwiftUI
import XCTest
@testable import Scroblebler

/// Runs the history import the way the app does: by showing MainView, here in an off-screen window.
@MainActor
final class HistoryBackfillTests: XCTestCase {
    private let proRequired = (status: 403, body: #"{"message":"Pro Required - The owner of this API key must have an active Pro subscription to call this method","error":33}"#)
    private let recentTracks = (status: 200, body: ##"{"recenttracks":{"track":[{"name":"Believe","artist":{"#text":"Cher"},"album":{"#text":"Believe"},"date":{"uts":"1700000000"}}]}}"##)
    /// What Libre.fm sends for a page past the end of the history (recorded 2026-12-24).
    private let librefmPastTheEnd = (status: 200, body: ##"{"error":{"#text":"Invalid resource specified","code":"7"}}"##)

    private let lastfm = ServiceCredentials(service: .lastfm, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)
    private let librefm = ServiceCredentials(service: .librefm, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)

    private let listenbrainz = ServiceCredentials(service: .listenbrainz, token: "key", username: "alice", profileUrl: nil, isSubscriber: false, isEnabled: true)
    /// Start of the page ListenBrainz sent with HTTP 200 on 2026-12-31.
    private let browserCheck = (status: 200, body: "<!DOCTYPE html><html><head><title>Verifying your browser</title>")

    private let defaults = Defaults.shared
    private let store = ListenStore.shared
    private var savedCredentials: [ServiceCredentials] = []
    private var savedMainService: ScrobbleService?
    private var window: NSWindow?

    override func setUp() async throws {
        savedCredentials = defaults.serviceCredentials
        savedMainService = defaults.mainServicePreference
        defaults.serviceCredentials = []
        defaults.mainServicePreference = nil
        resetBackfillState()
        for service in [ScrobbleService.lastfm, .librefm, .listenbrainz] {
            ScrobbleManager.shared.client(for: service)?.setCredentials(username: "alice", sessionKey: "key")
        }
        StubScrobbleAPI.responses = [:]
        StubScrobbleAPI.calls = []
        StubScrobbleAPI.detailedCalls = []
        URLProtocol.registerClass(StubScrobbleAPI.self)
    }

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        URLProtocol.unregisterClass(StubScrobbleAPI.self)
        defaults.serviceCredentials = savedCredentials
        defaults.mainServicePreference = savedMainService
        resetBackfillState()
        for listen in try await store.getRecent(limit: 1000) where listen.artist == "Cher" {
            try await store.delete(id: listen.id!)
        }
    }

    func testLastFmHistoryIsReadFromPage2OnceItAnswersAgain() async throws {
        defaults.serviceCredentials = [lastfm, librefm]
        for index in 0..<100 { try await insert("Song \(index)", at: 1_600_000_000 + index * 1000) }
        StubScrobbleAPI.responses = [
            "ws.audioscrobbler.com user.getRecentTracks": [proRequired],
            "libre.fm user.getRecentTracks": [recentTracks]
        ]
        showMainView()
        try await wait(for: "the first import to end") { self.defaults.historyBackfillLastSuccessAt != nil }
        XCTAssertFalse(defaults.historyBackfillComplete, "Last.fm's history is still missing")

        StubScrobbleAPI.responses["ws.audioscrobbler.com user.getRecentTracks"] = [recentTracks]
        StubScrobbleAPI.detailedCalls = []
        showMainView()
        try await wait(for: "the second import to end") { self.defaults.historyBackfillComplete }
        XCTAssert(StubScrobbleAPI.detailedCalls.contains("ws.audioscrobbler.com user.getRecentTracks 2"), "\(StubScrobbleAPI.detailedCalls)")
    }

    func testImportKeepsLocalLoves() async throws {
        defaults.serviceCredentials = [librefm]
        try await insert("Believe", at: 1_700_000_000, loved: true)
        StubScrobbleAPI.responses = ["user.getRecentTracks": [recentTracks]]

        showMainView()
        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }

        let listen = try await store.findByTimestamp(artist: "Cher", track: "Believe", timestamp: 1_700_000_000)
        XCTAssertNotNil(listen?.services["Libre.fm"], "The import must have reached this listen")
        XCTAssertEqual(listen?.loved, true)
    }

    func testHistoryIsImportedAfterLoggingInFromAnEmptyApp() async throws {
        StubScrobbleAPI.responses = ["user.getRecentTracks": [recentTracks]]
        showMainView()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(defaults.historyBackfillComplete, "Nothing was imported yet")

        defaults.addOrUpdateCredentials(librefm)
        defaults.mainServicePreference = .librefm
        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }
        XCTAssert(StubScrobbleAPI.detailedCalls.contains("libre.fm user.getRecentTracks 2"), "\(StubScrobbleAPI.detailedCalls)")
        let listen = try await store.findByTimestamp(artist: "Cher", track: "Believe", timestamp: 1_700_000_000)
        XCTAssertNotNil(listen, "The imported listen must be saved")
    }

    func testServiceAddedDuringAnImportIsImportedBeforeItCompletes() async throws {
        defaults.serviceCredentials = [lastfm]
        let track = ##"{"name":"Believe","artist":{"#text":"Cher"},"album":{"#text":"Believe"},"date":{"uts":"1700000000"}}"##
        let fullPage = (status: 200, body: #"{"recenttracks":{"track":["# + Array(repeating: track, count: 50).joined(separator: ",") + "]}}")
        StubScrobbleAPI.responses = [
            "ws.audioscrobbler.com user.getRecentTracks": [fullPage, fullPage, recentTracks],
            "libre.fm user.getRecentTracks": [recentTracks]
        ]
        showMainView()
        try await wait(for: "page 2") { StubScrobbleAPI.detailedCalls.contains("ws.audioscrobbler.com user.getRecentTracks 2") }

        defaults.addOrUpdateCredentials(librefm)

        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }
        XCTAssert(StubScrobbleAPI.detailedCalls.contains("libre.fm user.getRecentTracks 2"), "\(StubScrobbleAPI.detailedCalls)")
    }

    func testServiceAddedAfterAnImportIsImportedWithoutRelaunch() async throws {
        defaults.serviceCredentials = [lastfm]
        StubScrobbleAPI.responses = ["user.getRecentTracks": [recentTracks]]
        showMainView()
        try await wait(for: "the first import to end") { self.defaults.historyBackfillComplete }

        defaults.addOrUpdateCredentials(librefm)

        try await wait(for: "the second import to end") { self.defaults.historyBackfillComplete }
        XCTAssert(StubScrobbleAPI.detailedCalls.contains("libre.fm user.getRecentTracks 2"), "\(StubScrobbleAPI.detailedCalls)")
    }

    func testImportGoesOnAfterListenBrainzAsksToVerifyTheBrowser() async throws {
        defaults.serviceCredentials = [listenbrainz]
        StubScrobbleAPI.responses = ["listens": [listens(50, from: 1_700_000_000), browserCheck, listens(1, from: 1_600_000_000)]]

        showMainView()
        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }

        let oldest = try await store.findByTimestamp(artist: "Cher", track: "Song 1600000000", timestamp: 1_600_000_000)
        XCTAssertNotNil(oldest, "The page after the failed request must be imported")
    }

    func testScrobblingDuringAnImportDoesNotSendItBackToTheStart() async throws {
        defaults.serviceCredentials = [listenbrainz]
        StubScrobbleAPI.responses = ["listens": [listens(50, from: 1_700_000_000)]]
        showMainView()
        try await wait(for: "page 2") { StubScrobbleAPI.detailedCalls.contains { $0.contains("max_ts") } }

        StubScrobbleAPI.detailedCalls = []
        ScrobbleManager.shared.scrobbleCompletedTrigger += 1
        try await wait(for: "two more pages") { StubScrobbleAPI.detailedCalls.filter { $0.contains("max_ts") }.count >= 2 }
        XCTAssertFalse(StubScrobbleAPI.detailedCalls.contains { $0.contains(" listens ") && !$0.contains("max_ts") }, "\(StubScrobbleAPI.detailedCalls)")

        StubScrobbleAPI.responses = ["listens": [listens(1, from: 1_600_000_000)]]
        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }
    }

    func testUpgradeResetsTheCompletionStateOnce() {
        UserDefaults.standard.removeObject(forKey: "historyBackfillReset")
        defaults.historyBackfillComplete = true
        defaults.historyBackfillLastSuccessAt = Date.nowISO8601()

        XCTAssertFalse(Defaults().historyBackfillComplete)
        XCTAssertNil(defaults.historyBackfillLastSuccessAt)

        defaults.historyBackfillComplete = true
        XCTAssertTrue(Defaults().historyBackfillComplete, "Later launches must keep it")
    }

    func testUnloveSurvivesAReload() async throws {
        try await insert("Believe", at: 1_700_000_000, loved: true)
        try await insert("Believe", at: 1_700_001_000, loved: true)
        try await insert("Strong Enough", at: 1_700_002_000, loved: true)

        try await store.saveLoved(artist: "Cher", track: "Believe", loved: false)

        let listens = try await store.getRecent(limit: 1000).filter { $0.artist == "Cher" }
        XCTAssertEqual(listens.count, 3)
        XCTAssertEqual(listens.filter(\.loved).map(\.track), ["Strong Enough"])
    }

    func testSwitchingAServiceBackOnImportsItsHistory() {
        defaults.serviceCredentials = [librefm]
        defaults.toggleService(.librefm, enabled: false)
        defaults.historyBackfillComplete = true
        defaults.historyBackfillLastSuccessAt = Date.nowISO8601()

        defaults.toggleService(.librefm, enabled: true)

        XCTAssertFalse(defaults.historyBackfillComplete)
        XCTAssertNil(defaults.historyBackfillLastSuccessAt)
    }

    func testAddingAServiceImportsItsHistory() {
        defaults.historyBackfillComplete = true
        defaults.historyBackfillLastSuccessAt = Date.nowISO8601()

        defaults.addOrUpdateCredentials(librefm)

        XCTAssertFalse(defaults.historyBackfillComplete)
        XCTAssertNil(defaults.historyBackfillLastSuccessAt)
    }

    func testLibreFmPagePastTheEndIsEmpty() async throws {
        StubScrobbleAPI.responses = ["user.getRecentTracks": [librefmPastTheEnd]]
        let client = try XCTUnwrap(ScrobbleManager.shared.client(for: .librefm))

        let tracks = try await client.getRecentTracks(limit: 50, page: 3)

        XCTAssertEqual(tracks.count, 0)
    }

    func testLastFmHistoryIsLoadedOnceListenBrainzHasCopiedIt() async throws {
        defaults.isWaitingForLastFmCopy = true
        defaults.serviceCredentials = [listenbrainz]
        StubScrobbleAPI.responses = ["latest-import": [copyStatus("Synced", 1)], "listens": [listens(1, from: 1_600_000_000)]]
        showMainView()
        try await wait(for: "the import to end") { self.defaults.historyBackfillComplete }

        XCTAssert(StubScrobbleAPI.calls.first == "latest-import", "\(StubScrobbleAPI.calls)")
        XCTAssertFalse(defaults.isWaitingForLastFmCopy)
    }

    func testWaitsForListenBrainzToCopyEverything() async throws {
        StubScrobbleAPI.responses = ["latest-import": [
            (200, #"{"error":null,"latest_import":0,"musicbrainz_id":"alice","status":null}"#),
            browserCheck, copyStatus("Importing", 200), copyStatus("Synced", 350)
        ]]
        var counts: [Int] = []

        try await ListenBrainzClient().waitForLastFmCopy(username: "alice", pollInterval: 1_000_000) { counts.append($0) }

        XCTAssertEqual(counts, [0, 200])
        XCTAssertEqual(StubScrobbleAPI.calls.count, 4)
    }

    func testTellsWhyListenBrainzGaveUpCopying() async throws {
        let hidden = "Please disable privacy mode in the settings of your Last.fm account to allow importing listens."
        StubScrobbleAPI.responses = ["latest-import": [
            (200, #"{"error":{"retry":true,"message":"Encountered a rate limit."},"latest_import":0,"status":{"state":"Error","count":0}}"#),
            (200, #"{"error":{"retry":false,"message":"\#(hidden)"},"latest_import":0,"status":{"state":"Error","count":0}}"#),
            copyStatus("Synced", 1)
        ]]
        do {
            try await ListenBrainzClient().waitForLastFmCopy(username: "alice", pollInterval: 1_000_000) { _ in }
            XCTFail("It must stop")
        } catch {
            XCTAssertEqual(error.localizedDescription, hidden)
        }
    }

    // MARK: - Helpers

    /// What ListenBrainz says about its copy of a Last.fm history (shape recorded 2027-01-02).
    private func copyStatus(_ state: String, _ count: Int) -> (status: Int, body: String) {
        (200, #"{"error":null,"latest_import":1798844729,"musicbrainz_id":"alice","status":{"count":\#(count),"state":"\#(state)"}}"#)
    }

    /// A ListenBrainz history page: `count` songs without artwork, newest first, one second apart.
    private func listens(_ count: Int, from timestamp: Int) -> (status: Int, body: String) {
        let listens = (0..<count).map { index in
            #"{"listened_at":\#(timestamp - index),"recording_msid":"msid-\#(timestamp - index)","track_metadata":{"artist_name":"Cher","track_name":"Song \#(timestamp - index)","release_name":"Believe"}}"#
        }
        return (200, #"{"payload":{"listens":["# + listens.joined(separator: ",") + "]}}")
    }

    private func resetBackfillState() {
        defaults.historyBackfillComplete = false
        defaults.historyBackfillLastAttemptAt = nil
        defaults.historyBackfillLastSuccessAt = nil
        defaults.historyBackfillLastError = nil
        defaults.isWaitingForLastFmCopy = false
    }

    private func insert(_ track: String, at timestamp: Int, loved: Bool = false) async throws {
        _ = try await store.insert(Listen.fromAPI(
            artist: "Cher", album: "Believe", track: track, year: nil, duration: 200, listenedAt: timestamp,
            loved: loved, releaseMbid: nil, imageUrl: nil, sourceBundle: nil, services: [:]
        ))
    }

    private func showMainView() {
        let view = MainView()
            .environmentObject(Watcher())
            .environmentObject(ScrobbleManager.shared)
            .environmentObject(defaults)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.layoutIfNeeded()
        self.window = window
    }

    private func wait(for what: String, until condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssert(condition(), "Timed out waiting for \(what)")
    }
}
