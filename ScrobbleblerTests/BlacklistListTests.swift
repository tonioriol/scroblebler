import XCTest
@testable import Scroblebler

/// The blacklist list shown in the services section, tested on isolated database files
/// (never the shared one).
final class BlacklistListTests: XCTestCase {

    func testEmptyBlacklistHasNoEntries() async {
        let (db, url) = TestDatabase.createTemporary()
        defer { TestDatabase.cleanup(url: url) }
        let blacklist = LocalBlacklist(db: db)

        let entries = await blacklist.getAll()
        let count = await blacklist.count()

        XCTAssertTrue(entries.isEmpty)
        XCTAssertEqual(count, 0)
    }

    func testListIsNewestFirstAndSurvivesReopeningTheDatabase() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".db")
        defer { TestDatabase.cleanup(url: url) }

        // Insert out of order: newest-first must come from created_at, not insertion order.
        var db: LocalDatabase? = LocalDatabase(path: url.path)
        _ = try await db!.asyncWrite { db in
            try BlacklistEntry(id: nil, artist: "b", track: "middle",
                               createdAt: "2026-02-01T00:00:00.000Z",
                               updatedAt: "2026-02-01T00:00:00.000Z").insert(db)
            try BlacklistEntry(id: nil, artist: "a", track: "oldest",
                               createdAt: "2026-01-01T00:00:00.000Z",
                               updatedAt: "2026-01-01T00:00:00.000Z").insert(db)
        }
        try await LocalBlacklist(db: db!).add(artist: "C", track: "Newest")

        // Reopen the same file with a fresh database instance.
        db = nil
        let reopened = LocalBlacklist(db: LocalDatabase(path: url.path))
        let entries = await reopened.getAll()

        XCTAssertEqual(entries.map(\.track), ["newest", "middle", "oldest"])
    }
}
