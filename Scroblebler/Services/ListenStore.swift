import Foundation
import Combine
import GRDB

/// Pure storage layer for listen data (repository pattern)
/// Single source of truth for current listen and history
@MainActor
class ListenStore: ObservableObject {
    static let shared = ListenStore()

    // MARK: - Published State

    /// Currently playing listen (single source of truth)
    @Published private(set) var currentListen: Listen?

    /// History listens (only scrobbled listens from API)
    @Published private(set) var history: [Listen] = []

    /// Bumps whenever the underlying listens table changes in a way that affects derived values
    /// like playcount (COUNT queries).
    @Published private(set) var listensRevision: Int = 0

    private let db = LocalDatabase.shared
    private init() {}

    private func bumpListensRevision() {
        listensRevision += 1
    }

    // MARK: - Current Listen Management

    /// Set current listen (from media player)
    func setCurrentListen(_ listen: Listen) {
        currentListen = listen
        Logger.info("Set current listen: \(listen.track) by \(listen.artist)", log: Logger.playback)
    }

    /// Update current listen with enriched data
    func updateCurrentListen(_ listen: Listen) {
        currentListen = listen
        let artworkBytes = listen.artwork?.count ?? 0
        Logger.debug(
            "Updated current listen: \(listen.track) by \(listen.artist) [artworkBytes=\(artworkBytes)]",
            log: Logger.ui
        )
    }

    /// Clear current listen
    func clearCurrentListen() {
        currentListen = nil
        Logger.info("Cleared current listen", log: Logger.playback)
    }

    // MARK: - History Management

    /// Replace history (for page 1 refresh).
    /// Skips the assignment when the ID sequence is unchanged to avoid unnecessary SwiftUI diffs.
    func setHistory(_ listens: [Listen]) {
        let oldIDs = history.map { $0.id }
        let newIDs = listens.map { $0.id }
        guard oldIDs != newIDs else {
            Logger.debug("setHistory skipped: \(listens.count) listens unchanged", log: Logger.sync)
            return
        }
        history = listens
        Logger.info("Set history: \(listens.count) listens", log: Logger.sync)
    }

    /// Append to history (for pagination)
    func appendHistory(_ listens: [Listen]) {
        // De-duplicate by canonical key
        let existingKeys = Set(history.map { $0.canonicalKey })
        let newListens = listens.filter { !existingKeys.contains($0.canonicalKey) }
        history = history + newListens
        Logger.info("Appended \(newListens.count) listens to history", log: Logger.sync)
    }

    /// Trim oldest (front) items to keep memory bounded. Returns how many were removed.
    @discardableResult
    func trimHistoryFront(keepLast count: Int) -> Int {
        guard history.count > count else { return 0 }
        let excess = history.count - count
        history.removeFirst(excess)
        Logger.info("Trimmed \(excess) items from front of history (now \(history.count))", log: Logger.sync)
        return excess
    }

    /// Clear all history
    func clearHistory() {
        history = []
        Logger.info("Cleared history", log: Logger.ui)
    }

    // MARK: - Update Operations

    /// Update listen in history by canonical key
    func updateListen(artist: String, track: String, mutation: (inout Listen) -> Void) {
        let key = ListenIdentity.key(artist: artist, track: track)

        // Update in history
        if let index = history.firstIndex(where: { $0.canonicalKey == key }) {
            var updated = history[index]
            mutation(&updated)
            var copy = history
            copy[index] = updated
            history = copy
            Logger.debug("Updated listen in history: \(artist) - \(track)", log: Logger.ui)
        }

        // Update current listen if it matches
        if let current = currentListen, current.canonicalKey == key {
            var updated = current
            mutation(&updated)
            currentListen = updated
            Logger.debug("Updated current listen: \(artist) - \(track)", log: Logger.ui)
        }
    }

    /// Find listen in history or current listen
    func findListen(artist: String, track: String) -> Listen? {
        let key = ListenIdentity.key(artist: artist, track: track)

        // Check current listen first
        if let current = currentListen, current.canonicalKey == key {
            return current
        }

        // Check history
        return history.first(where: { $0.canonicalKey == key })
    }

    // MARK: - Query Operations

    /// Check if listen is loved
    func isLoved(artist: String, track: String) -> Bool {
        return findListen(artist: artist, track: track)?.loved ?? false
    }

    /// Get playcount for listen (computed via COUNT query)
    func playcount(artist: String, track: String) async throws -> Int {
        return try await db.asyncRead { db in
            try Listen
                .filter(Listen.Columns.artist.collating(.nocase) == artist)
                .filter(Listen.Columns.track.collating(.nocase) == track)
                .fetchCount(db)
        }
    }

    // MARK: - CRUD Operations (SQLite)

    /// Insert new listen
    func insert(_ listen: Listen) async throws -> Listen {
        let inserted = try await db.asyncWrite { db in
            var insertedListen = listen
            try insertedListen.insert(db)
            if insertedListen.id == nil {
                insertedListen.id = db.lastInsertedRowID
            }
            return insertedListen
        }
        Logger.debug("Inserted listen: \(inserted.track) by \(inserted.artist)", log: Logger.sync)
        bumpListensRevision()
        return inserted
    }

    /// Update existing listen
    func update(_ listen: Listen) async throws {
        try await db.asyncWrite { db in
            try listen.update(db)
        }
        Logger.debug("Updated listen: \(listen.track) by \(listen.artist)", log: Logger.sync)
    }

    /// Save the loved state of every listen of a track
    func saveLoved(artist: String, track: String, loved: Bool) async throws {
        _ = try await db.asyncWrite { db in
            try Listen
                .filter(Listen.Columns.artist.collating(.nocase) == artist)
                .filter(Listen.Columns.track.collating(.nocase) == track)
                .updateAll(db, Listen.Columns.loved.set(to: loved))
        }
    }

    /// Delete listen by ID
    func delete(id: Int64) async throws {
        _ = try await db.asyncWrite { db in
            try Listen.deleteOne(db, key: id)
        }

        // Keep in-memory published state in sync.
        if let index = history.firstIndex(where: { $0.id == id }) {
            var copy = history
            copy.remove(at: index)
            history = copy
        }
        if currentListen?.id == id {
            currentListen = nil
        }

        Logger.debug("Deleted listen with id: \(id)", log: Logger.sync)
        bumpListensRevision()
    }

    /// Fetch a single listen by row id.
    func get(id: Int64) async throws -> Listen? {
        try await db.asyncRead { db in
            try Listen.fetchOne(db, key: id)
        }
    }

    // MARK: - Service State Management

    /// Update service state for a listen
    func updateServiceState(listenId: Int64, service: String, state: ServiceSyncState) async throws {
        let updatedListen: Listen? = try await db.asyncWrite { db in
            guard var listen = try Listen.fetchOne(db, key: listenId) else {
                return nil
            }

            listen.services[service] = state
            listen.updatedAt = Date.nowISO8601()
            try listen.update(db)
            return listen
        }

        // Keep in-memory published state in sync so SwiftUI updates immediately.
        if let updatedListen {
            if let index = history.firstIndex(where: { $0.id == listenId }) {
                var copy = history
                copy[index] = updatedListen
                history = copy
            }
            if currentListen?.id == listenId {
                currentListen = updatedListen
            }
        }

        Logger.info("Updated service state for listen \(listenId) service \(service)", log: Logger.sync)
    }

    /// Mark service as synced
    func markSynced(listenId: Int64, service: String, timestamp: Int?, recordingMsid: String?) async throws {
        // Preserve identifiers if we already have them, but always update the status.
        // This avoids accidentally dropping timestamp/MSID on sync completion.
        let existingState: ServiceSyncState? = try? await db.asyncRead { db in
            guard let listen = try Listen.fetchOne(db, key: listenId) else { return nil }
            return listen.services[service]
        }

        var state = existingState ?? ServiceSyncState(status: .synced)
        state.status = .synced
        if state.timestamp == nil { state.timestamp = timestamp }
        if state.recordingMsid == nil { state.recordingMsid = recordingMsid }
        state.error = nil
        state.retryCount = 0
        state.lastAttemptAt = Date.nowISO8601()
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// Mark service as failed. An outage doesn't count as a try, so the listen is retried until the service is back.
    func markFailed(listenId: Int64, service: String, error: Error) async throws {
        let existingState: ServiceSyncState? = try? await db.asyncRead { db in
            guard let listen = try Listen.fetchOne(db, key: listenId) else { return nil }
            return listen.services[service]
        }

        var state = existingState ?? ServiceSyncState(status: .failed)
        state.status = .failed
        state.error = error.localizedDescription
        if !NetworkClient.isOutage(error) { state.retryCount += 1 }
        state.lastAttemptAt = Date.nowISO8601()
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// Mark service deletion as failed (no more retries; user may need to delete manually).
    func markDeleteFailed(listenId: Int64, service: String, error: String) async throws {
        let existingState: ServiceSyncState? = try? await db.asyncRead { db in
            guard let listen = try Listen.fetchOne(db, key: listenId) else { return nil }
            return listen.services[service]
        }

        var state = existingState ?? ServiceSyncState(status: .deleteFailed)
        state.status = .deleteFailed
        state.error = error
        state.retryCount = (existingState?.retryCount ?? 0) + 1
        state.lastAttemptAt = Date.nowISO8601()
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// Mark service as pending (used for retries)
    func markPending(listenId: Int64, service: String) async throws {
        let existingState: ServiceSyncState? = try? await db.asyncRead { db in
            guard let listen = try Listen.fetchOne(db, key: listenId) else { return nil }
            return listen.services[service]
        }

        var state = existingState ?? ServiceSyncState(status: .pending)
        state.status = .pending
        state.error = nil
        state.lastAttemptAt = Date.nowISO8601()
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// Mark service as deleted
    func markDeleted(listenId: Int64, service: String) async throws {
        let state = ServiceSyncState(status: .deleted)
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// Delete listens that are fully deleted across all currently-enabled services.
    ///
    /// This keeps the DB tidy and ensures the UI history list eventually drops items the user
    /// successfully deleted everywhere.
    func pruneFullyDeleted(enabledServices: [ScrobbleService], limit: Int = 200) async {
        guard !enabledServices.isEmpty else { return }

        do {
            let candidates = try await getRecent(limit: 2000)
            let enabledKeys = Set(enabledServices.map { $0.rawValue })

            var deletedCount = 0
            for listen in candidates {
                guard deletedCount < limit else { break }
                guard let id = listen.id else { continue }

                let isFullyDeleted = enabledKeys.allSatisfy { key in
                    listen.services[key]?.status == .deleted
                }

                if isFullyDeleted {
                    try? await delete(id: id)
                    deletedCount += 1
                }
            }

            // Also refresh the published history so the UI drops pruned rows.
            // Best-effort and conservative; history is always derived from SQLite.
            if deletedCount > 0 {
                let currentLimit = history.count
                if currentLimit > 0 {
                    try? await refreshHistory(limit: currentLimit)
                }
            }

            if deletedCount > 0 {
                Logger.info("Pruned \(deletedCount) fully-deleted listens", log: Logger.sync)
            }
        } catch {
            Logger.error("Failed to prune fully-deleted listens: \(error)", log: Logger.sync)
        }
    }

    /// Mark service as delete pending (used for delete retries)
    func markDeletePending(listenId: Int64, service: String) async throws {
        let existingState: ServiceSyncState? = try? await db.asyncRead { db in
            guard let listen = try Listen.fetchOne(db, key: listenId) else { return nil }
            return listen.services[service]
        }

        var state = existingState ?? ServiceSyncState(status: .deletePending)
        state.status = .deletePending
        state.error = nil
        state.retryCount = (existingState?.retryCount ?? 0) + 1
        state.lastAttemptAt = Date.nowISO8601()
        try await updateServiceState(listenId: listenId, service: service, state: state)
    }

    /// The one of these apps that played the most recent listen
    func lastSource(among apps: [String]) async throws -> String? {
        try await db.asyncRead { db in
            try Listen
                .filter(apps.contains(Listen.Columns.sourceBundle))
                .order(Listen.Columns.listenedAt.desc)
                .fetchOne(db)?
                .sourceBundle
        }
    }

    // MARK: - Bulk Operations

    /// Get recent listens
    func getRecent(limit: Int) async throws -> [Listen] {
        try await db.asyncRead { db in
            try Listen
                .order(Listen.Columns.listenedAt.desc)
                .limit(limit)
                .fetchAll(db)
        }
    }

    /// Get recent listens, excluding listens that are fully deleted across all enabled services.
    func getRecentVisible(limit: Int, enabledServices: [ScrobbleService]) async throws -> [Listen] {
        return try await getRecentVisible(limit: limit, offset: 0, enabledServices: enabledServices)
    }

    /// Get recent visible listens with offset for deep pagination.
    func getRecentVisible(limit: Int, offset: Int, enabledServices: [ScrobbleService]) async throws -> [Listen] {
        let enabledKeys = Set(enabledServices.map { $0.rawValue })

        // Over-fetch to account for filtering out deleted listens.
        let fetchLimit = max(100, limit * 3)
        let listens = try await db.asyncRead { db in
            try Listen
                .order(Listen.Columns.listenedAt.desc)
                .limit(fetchLimit, offset: offset)
                .fetchAll(db)
        }

        return Array(listens.filter { isVisible($0, enabledKeys: enabledKeys) }.prefix(limit))
    }

    /// Search listens by artist/track/album in SQLite.
    ///
    /// Note: we still apply the same "fully deleted across enabled services" visibility rule.
    func search(query: String, limit: Int, enabledServices: [ScrobbleService]) async throws -> [Listen] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            return try await getRecentVisible(limit: limit, enabledServices: enabledServices)
        }

        // Escape LIKE wildcards so the query behaves as a literal substring match.
        let escaped = q
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")

        let pattern = "%\(escaped)%"
        let enabledKeys = Set(enabledServices.map { $0.rawValue })

        let listens = try await db.asyncRead { db in
            try Listen
                .filter(
                    sql: "(artist LIKE ? ESCAPE '\\' OR track LIKE ? ESCAPE '\\' OR album LIKE ? ESCAPE '\\')",
                    arguments: [pattern, pattern, pattern]
                )
                .order(Listen.Columns.listenedAt.desc)
                .limit(max(100, limit * 3))
                .fetchAll(db)
        }

        return Array(listens.filter { isVisible($0, enabledKeys: enabledKeys) }.prefix(limit))
    }

    // MARK: - Visibility Filter

    /// A listen is visible when at least one enabled service has NOT deleted it.
    private func isVisible(_ listen: Listen, enabledKeys: Set<String>) -> Bool {
        guard !enabledKeys.isEmpty else { return true }
        return enabledKeys.contains { listen.services[$0]?.status != .deleted }
    }

    /// Total listens in local database
    func countListens() async throws -> Int {
        try await db.asyncRead { db in
            try Listen.fetchCount(db)
        }
    }

    /// Get pending listens for a service
    func getPending(service: String) async throws -> [Listen] {
        try await db.asyncRead { db in
            try Listen
                .filter(sql: "json_extract(services, '$.\"\(service)\".status') = 'pending'")
                .order(Listen.Columns.listenedAt.desc)
                .fetchAll(db)
        }
    }

    /// Get delete-pending listens for a service
    func getDeletePending(service: String, maxRetryCount: Int, retryAfterSeconds: TimeInterval) async throws -> [Listen] {
        let cutoff = Date(timeIntervalSinceNow: -retryAfterSeconds).toISO8601()
        let statusPath = "$.\"\(service)\".status"
        let retryPath = "$.\"\(service)\".retryCount"
        let lastAttemptPath = "$.\"\(service)\".lastAttemptAt"

        return try await db.asyncRead { db in
            try Listen
                .filter(sql: "json_extract(services, '\(statusPath)') = 'deletePending'")
                .filter(sql: "COALESCE(json_extract(services, '\(retryPath)'), 0) < ?", arguments: [maxRetryCount])
                .filter(sql: "json_extract(services, '\(lastAttemptPath)') IS NULL OR json_extract(services, '\(lastAttemptPath)') <= ?", arguments: [cutoff])
                .order(Listen.Columns.listenedAt.desc)
                .fetchAll(db)
        }
    }

    /// Get failed listens that are eligible for retry
    func getRetryableFailed(service: String, maxRetryCount: Int, retryAfterSeconds: TimeInterval) async throws -> [Listen] {
        let cutoff = Date(timeIntervalSinceNow: -retryAfterSeconds).toISO8601()
        let statusPath = "$.\"\(service)\".status"
        let retryPath = "$.\"\(service)\".retryCount"
        let lastAttemptPath = "$.\"\(service)\".lastAttemptAt"

        return try await db.asyncRead { db in
            try Listen
                .filter(sql: "json_extract(services, '\(statusPath)') = 'failed'")
                .filter(sql: "COALESCE(json_extract(services, '\(retryPath)'), 0) < ?", arguments: [maxRetryCount])
                .filter(sql: "json_extract(services, '\(lastAttemptPath)') IS NULL OR json_extract(services, '\(lastAttemptPath)') <= ?", arguments: [cutoff])
                .order(Listen.Columns.listenedAt.desc)
                .fetchAll(db)
        }
    }

    /// Find by canonical key
    func findByCanonicalKey(_ key: String) async throws -> Listen? {
        let parts = key.components(separatedBy: "|")
        guard parts.count == 2 else { return nil }
        let artist = parts[0]
        let track = parts[1]

        return try await db.asyncRead { db in
            try Listen
                .filter(Listen.Columns.artist.collating(.nocase) == artist)
                .filter(Listen.Columns.track.collating(.nocase) == track)
                .fetchOne(db)
        }
    }

    /// Find by timestamp
    func findByTimestamp(artist: String, track: String, timestamp: Int) async throws -> Listen? {
        try await db.asyncRead { db in
            try Listen
                .filter(Listen.Columns.artist.collating(.nocase) == artist)
                .filter(Listen.Columns.track.collating(.nocase) == track)
                .filter(abs(Listen.Columns.listenedAt - timestamp) <= 60)
                .fetchOne(db)
        }
    }

    /// Find a listen of this track that started within the range
    func findStarted(artist: String, track: String, in range: ClosedRange<Int>) async throws -> Listen? {
        try await db.asyncRead { db in
            try Listen
                .filter(Listen.Columns.artist.collating(.nocase) == artist)
                .filter(Listen.Columns.track.collating(.nocase) == track)
                .filter(range.contains(Listen.Columns.listenedAt))
                .fetchOne(db)
        }
    }

    /// Refresh history from SQLite (always from the top / newest).
    func refreshHistory(limit: Int) async throws {
        let enabled = Defaults.shared.enabledServices.map { $0.service }
        let listens = try await getRecentVisible(limit: limit, enabledServices: enabled)
        setHistory(listens)
    }

    /// Fetch the next page from SQLite and append to in-memory history.
    /// Returns the number of new (deduplicated) items added.
    @discardableResult
    func loadMoreHistory(limit: Int, offset: Int) async throws -> Int {
        let enabled = Defaults.shared.enabledServices.map { $0.service }
        let newListens = try await getRecentVisible(limit: limit, offset: offset, enabledServices: enabled)

        let existingIDs = Set(history.compactMap { $0.id })
        let unique = newListens.filter { $0.id == nil || !existingIDs.contains($0.id!) }
        guard !unique.isEmpty else { return 0 }

        history += unique
        Logger.info("Appended \(unique.count) listens to history (offset=\(offset))", log: Logger.sync)
        return unique.count
    }

    /// Oldest listen timestamp in the local database (smallest listenedAt value).
    func oldestTimestamp() async throws -> Int? {
        try await db.asyncRead { db in
            try Int.fetchOne(db, sql: "SELECT MIN(listenedAt) FROM listen")
        }
    }

    /// Prune old listens
    func pruneOld(keepDays: Int) async throws {
        let cutoffDate = Calendar.current.date(byAdding: .day, value: -keepDays, to: Date())!
        let cutoffTimestamp = Int(cutoffDate.timeIntervalSince1970)

        _ = try await db.asyncWrite { db in
            try Listen
                .filter(Listen.Columns.listenedAt < cutoffTimestamp)
                .deleteAll(db)
        }
        Logger.info("Pruned listens older than \(keepDays) days", log: Logger.sync)
    }
}
