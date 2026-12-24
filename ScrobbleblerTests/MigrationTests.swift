import XCTest
import GRDB
@testable import Scroblebler

/// Regression tests for "duplicate column name: image_url" at launch (#1):
/// v4 creates listens.image_url and v6 used to add it again.
final class MigrationTests: XCTestCase {

    private let migrator = LocalDatabase().migrator

    func testFreshDatabaseMigratesFromScratch() throws {
        let dbQueue = try DatabaseQueue()

        try migrator.migrate(dbQueue)

        try assertFullyMigrated(dbQueue)
    }

    /// Created before v4 had image_url: v1 to v5 applied, no column and no v6 record.
    func testDatabaseWithoutImageURLGetsTheColumnAndKeepsItsListens() throws {
        let dbQueue = try DatabaseQueue()
        try migrator.migrate(dbQueue)
        try dbQueue.write { db in
            try db.execute(sql: "ALTER TABLE listens DROP COLUMN image_url")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v6_listens_image_url'")
            try insertListen(db)
        }

        try migrator.migrate(dbQueue)

        try assertFullyMigrated(dbQueue)
        XCTAssertEqual(try dbQueue.read { try String.fetchAll($0, sql: "SELECT track FROM listens") }, ["Song"])
    }

    /// Left behind by the crash in v1.0.0 and v1.1.0: v1 to v4 applied, so the column
    /// exists, but v6 failed and was never recorded.
    func testDatabaseLeftByTheCrashFinishesMigrating() throws {
        let dbQueue = try DatabaseQueue()
        try migrator.migrate(dbQueue, upTo: "v4_listens")
        try dbQueue.write(insertListen)

        try migrator.migrate(dbQueue)

        try assertFullyMigrated(dbQueue)
        XCTAssertEqual(try dbQueue.read { try String.fetchAll($0, sql: "SELECT track FROM listens") }, ["Song"])
    }

    private func insertListen(_ db: Database) throws {
        try db.execute(sql: """
            INSERT INTO listens (track, artist, listened_at, created_at, updated_at)
            VALUES ('Song', 'Artist', 1, '', '')
        """)
    }

    private func assertFullyMigrated(_ dbQueue: DatabaseQueue, line: UInt = #line) throws {
        try dbQueue.read { db in
            XCTAssertTrue(try migrator.hasCompletedMigrations(db), line: line)
            XCTAssertTrue(try db.columns(in: "listens").contains { $0.name == "image_url" }, line: line)
            XCTAssertFalse(try db.tableExists("listenbrainz_cache"), line: line)
        }
    }
}
