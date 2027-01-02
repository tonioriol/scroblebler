import Foundation
import AppKit

class Defaults: ObservableObject {
    static let shared = Defaults()

    private let defaults = UserDefaults.standard

    private enum Keys {
        static let historyBackfillLastAttemptAt = "historyBackfillLastAttemptAt"
        static let historyBackfillLastSuccessAt = "historyBackfillLastSuccessAt"
        static let historyBackfillLastError = "historyBackfillLastError"
        static let isWaitingForLastFmCopy = "isWaitingForLastFmCopy"
        static let historyBackfillComplete = "historyBackfillComplete"
    }

    @Published var firstRun: Bool {
        didSet {
            if firstRun {
                defaults.removeObject(forKey: "firstRun")
            } else {
                defaults.set("false", forKey: "firstRun")
            }
        }
    }

    @Published var serviceCredentials: [ServiceCredentials] = [] {
        didSet {
            saveServiceCredentials()
        }
    }

    @Published var mainServicePreference: ScrobbleService? {
        didSet {
            if let service = mainServicePreference {
                defaults.set(service.rawValue, forKey: "mainServicePreference")
            } else {
                defaults.removeObject(forKey: "mainServicePreference")
            }
        }
    }

    /// Bundle ids of the apps seen playing something, listed in the settings.
    @Published private(set) var seenMusicApps: [String] = [] {
        didSet { defaults.set(seenMusicApps, forKey: "seenMusicApps") }
    }

    /// Apps the user switched on or off in the settings, by bundle id.
    @Published private var musicAppChoices: [String: Bool] = [:] {
        didSet { defaults.set(musicAppChoices, forKey: "musicAppChoices") }
    }

    init() {
        seenMusicApps = defaults.stringArray(forKey: "seenMusicApps") ?? []
        musicAppChoices = defaults.dictionary(forKey: "musicAppChoices") as? [String: Bool] ?? [:]
        firstRun = defaults.string(forKey: "firstRun") == nil
        picture = defaults.data(forKey: "picture")

        if let serviceRaw = defaults.string(forKey: "mainServicePreference"),
           let service = ScrobbleService(rawValue: serviceRaw) {
            mainServicePreference = service
        } else {
            mainServicePreference = nil
        }

        if let data = defaults.data(forKey: "serviceCredentials"),
           let decoded = try? JSONDecoder().decode([ServiceCredentials].self, from: data) {
            serviceCredentials = decoded
        } else {
            serviceCredentials = []
            migrateLegacyCredentials()
        }

        resetHistoryBackfillOnce()

        // Migrate blacklist from UserDefaults to SQLite
        Task {
            await migrateBlacklistToSQLite()
        }
    }

    /// Versions up to 1.2.1 could mark the history import complete without importing everything,
    /// so import it once more. Listens we already have are merged, not duplicated.
    private func resetHistoryBackfillOnce() {
        guard defaults.bool(forKey: "historyBackfillReset") == false else { return }

        resetHistoryBackfill()
        defaults.set(true, forKey: "historyBackfillReset")
    }

    private func migrateBlacklistToSQLite() async {
        // Check if migration already done
        guard defaults.bool(forKey: "blacklistMigratedToSQLite") == false else { return }

        // Get old blacklist data
        guard let oldBlacklist = defaults.stringArray(forKey: "blacklistedTracks"), !oldBlacklist.isEmpty else {
            defaults.set(true, forKey: "blacklistMigratedToSQLite")
            return
        }

        Logger.info("Migrating \(oldBlacklist.count) blacklist entries from UserDefaults to SQLite", log: Logger.scrobbling)

        for entry in oldBlacklist {
            let components = entry.components(separatedBy: "|||")
            guard components.count == 2 else { continue }

            let artist = components[0]
            let track = components[1]

            try? await LocalBlacklist.shared.add(artist: artist, track: track)
        }

        // Mark migration complete and clean up old data
        defaults.set(true, forKey: "blacklistMigratedToSQLite")
        defaults.removeObject(forKey: "blacklistedTracks")

        Logger.info("Blacklist migration complete", log: Logger.scrobbling)
    }

    private func migrateLegacyCredentials() {
        // Migrate legacy Last.fm credentials
        if let token = defaults.string(forKey: "token"),
           let name = defaults.string(forKey: "name") {
            let creds = ServiceCredentials(
                service: .lastfm,
                token: token,
                username: name,
                profileUrl: defaults.string(forKey: "url"),
                isSubscriber: defaults.bool(forKey: "pro"),
                isEnabled: true
            )
            serviceCredentials.append(creds)

            // Clean up legacy keys
            defaults.removeObject(forKey: "token")
            defaults.removeObject(forKey: "name")
            defaults.removeObject(forKey: "pro")
            defaults.removeObject(forKey: "url")
            defaults.removeObject(forKey: "picture")
        }

        // Migrate legacy Libre.fm credentials
        if let librefmToken = defaults.string(forKey: "librefmToken"),
           let librefmName = defaults.string(forKey: "librefmName") {
            let creds = ServiceCredentials(
                service: .librefm,
                token: librefmToken,
                username: librefmName,
                profileUrl: defaults.string(forKey: "librefmUrl"),
                isSubscriber: false,
                isEnabled: defaults.bool(forKey: "scrobbleToLibrefm")
            )
            serviceCredentials.append(creds)

            // Clean up legacy keys
            defaults.removeObject(forKey: "librefmToken")
            defaults.removeObject(forKey: "librefmName")
            defaults.removeObject(forKey: "librefmUrl")
            defaults.removeObject(forKey: "scrobbleToLibrefm")
        }

        if !serviceCredentials.isEmpty {
            saveServiceCredentials()
        }
    }

    private func saveServiceCredentials() {
        if let encoded = try? JSONEncoder().encode(serviceCredentials) {
            defaults.set(encoded, forKey: "serviceCredentials")
        }
    }

    func addOrUpdateCredentials(_ credentials: ServiceCredentials) {
        Logger.info("Connected \(credentials.service.displayName) as \(credentials.username)", log: Logger.authentication)
        if let index = serviceCredentials.firstIndex(where: { $0.service == credentials.service }) {
            serviceCredentials[index] = credentials
        } else {
            serviceCredentials.append(credentials)
            // The new service's history is still to be imported.
            resetHistoryBackfill()
        }
    }

    func resetHistoryBackfill() {
        historyBackfillComplete = false
        historyBackfillLastSuccessAt = nil
    }

    func removeCredentials(for service: ScrobbleService) {
        Logger.info("Logged out of \(service.displayName)", log: Logger.authentication)
        serviceCredentials.removeAll { $0.service == service }

        // Clear main preference if removing the main service
        if mainServicePreference == service {
            mainServicePreference = nil
        }

        // Clear profile picture when logging out of Last.fm
        if service == .lastfm {
            picture = nil
        }
    }

    func credentials(for service: ScrobbleService) -> ServiceCredentials? {
        serviceCredentials.first { $0.service == service }
    }

    func toggleService(_ service: ScrobbleService, enabled: Bool) {
        Logger.info("\(service.displayName) turned \(enabled ? "on" : "off")", log: Logger.ui)
        if let index = serviceCredentials.firstIndex(where: { $0.service == service }) {
            serviceCredentials[index].isEnabled = enabled
            // An import may have completed without this service while it was off.
            if enabled { resetHistoryBackfill() }
        }
    }

    var enabledServices: [ServiceCredentials] {
        serviceCredentials.filter { $0.isEnabled }
    }

    var primaryService: ServiceCredentials? {
        if let preference = mainServicePreference,
           let credential = serviceCredentials.first(where: { $0.service == preference }) {
            return credential
        }
        return enabledServices.first
    }

    // New setting for remote listen import
    var importRemoteListens: Bool {
        get { defaults.bool(forKey: "importRemoteListens") }
        set { defaults.set(newValue, forKey: "importRemoteListens") }
    }

    // MARK: - History Backfill Tracking

    /// Timestamp (ISO8601) of the last time we *attempted* to run the history backfill job.
    var historyBackfillLastAttemptAt: String? {
        get { defaults.string(forKey: Keys.historyBackfillLastAttemptAt) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Keys.historyBackfillLastAttemptAt)
            } else {
                defaults.removeObject(forKey: Keys.historyBackfillLastAttemptAt)
            }
        }
    }

    /// Timestamp (ISO8601) of the last time the history backfill job finished successfully.
    var historyBackfillLastSuccessAt: String? {
        get { defaults.string(forKey: Keys.historyBackfillLastSuccessAt) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Keys.historyBackfillLastSuccessAt)
            } else {
                defaults.removeObject(forKey: Keys.historyBackfillLastSuccessAt)
            }
        }
    }

    /// Last error message (if any) from a history backfill attempt.
    var historyBackfillLastError: String? {
        get { defaults.string(forKey: Keys.historyBackfillLastError) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Keys.historyBackfillLastError)
            } else {
                defaults.removeObject(forKey: Keys.historyBackfillLastError)
            }
        }
    }

    /// Whether ListenBrainz is still copying the Last.fm history, which is loaded here once it ends.
    var isWaitingForLastFmCopy: Bool {
        get { defaults.bool(forKey: Keys.isWaitingForLastFmCopy) }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Keys.isWaitingForLastFmCopy)
        }
    }

    /// Whether the full history backfill has reached the end of remote data.
    /// Unlike `historyBackfillLastSuccessAt`, this is only set when the backfill truly exhausted
    /// all remote pages (fetchedCount < limitPerPage). It is NOT set when backfill completes
    /// partially due to errors.
    var historyBackfillComplete: Bool {
        get { defaults.bool(forKey: Keys.historyBackfillComplete) }
        set { defaults.set(newValue, forKey: Keys.historyBackfillComplete) }
    }

    // Legacy properties for backward compatibility with views
    var name: String? { primaryService?.username }
    var pro: Bool? { primaryService?.isSubscriber }
    var url: String? { primaryService?.profileUrl }

    @Published var picture: Data? {
        didSet {
            if let data = picture {
                defaults.set(data, forKey: "picture")
            } else {
                defaults.removeObject(forKey: "picture")
            }
        }
    }

    func reset() {
        serviceCredentials = []
        picture = nil
    }

    // MARK: - Music apps

    func addSeenMusicApp(_ bundleId: String) {
        if !seenMusicApps.contains(bundleId) {
            seenMusicApps.append(bundleId)
        }
    }

    /// Whether plays from this app are scrobbled: the user's choice, else on for known music players.
    func isMusicAppEnabled(_ bundleId: String) -> Bool {
        musicAppChoices[bundleId] ?? MusicValidator.trustedPlayers.contains(bundleId)
    }

    func toggleMusicApp(_ bundleId: String, enabled: Bool) {
        Logger.info("Music app \(bundleId) turned \(enabled ? "on" : "off")", log: Logger.ui)
        musicAppChoices[bundleId] = enabled
    }

    // MARK: - Blacklist

    func toggleBlacklist(artist: String, track: String) async {
        let isCurrentlyBlacklisted = await LocalBlacklist.shared.contains(artist: artist, track: track)
        if isCurrentlyBlacklisted {
            try? await LocalBlacklist.shared.remove(artist: artist, track: track)
        } else {
            try? await LocalBlacklist.shared.add(artist: artist, track: track)
        }
    }

    func isBlacklisted(artist: String, track: String) async -> Bool {
        await LocalBlacklist.shared.contains(artist: artist, track: track)
    }
}
