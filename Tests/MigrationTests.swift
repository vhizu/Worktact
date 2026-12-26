import Foundation
import SQLite3
import Testing
@testable import Worktact

struct MigrationTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func inspect<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let result = sqlite3_open(root.appending(path: "work.sqlite").path, &handle)
        defer { sqlite3_close(handle) }
        try #require(result == SQLITE_OK)
        return try body(try #require(handle))
    }

    private func integer(_ db: OpaquePointer, _ sql: String) throws -> Int32 {
        var statement: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_step(statement) == SQLITE_ROW)
        return sqlite3_column_int(statement, 0)
    }

    @Test func interruptedFirstMigrationCanRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try inspect { db in
            let sql = "CREATE TABLE grdb_migrations(identifier TEXT NOT NULL PRIMARY KEY)"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let initial = try await LocalRepository(root: root).open()
        #expect(initial == FoundationState())
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            #expect(count == 1)
        }
    }

    @Test func conflictingTableRollsBackEntireMigration() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try inspect { db in
            let sql = "CREATE TABLE cardLayout(id INTEGER); INSERT INTO cardLayout VALUES(41)"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let store = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await store.open() }
        try inspect { db in
            let count = try integer(db, "SELECT count(*) FROM sqlite_master WHERE name='profile'")
            let value = try integer(db, "SELECT id FROM cardLayout")
            #expect(count == 0)
            #expect(value == 41)
        }
    }

    @Test func newerSchemaRemainsUntouched() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try inspect { db in
            let sql = """
                CREATE TABLE grdb_migrations(identifier TEXT PRIMARY KEY);
                INSERT INTO grdb_migrations VALUES ('foundation-v1'), ('unknown-future');
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let store = LocalRepository(root: root)
        await #expect(throws: StoreFailure.unsupported) { try await store.open() }
        try inspect { db in
            let migrations = try integer(db, "SELECT count(*) FROM grdb_migrations")
            let tables = try integer(db, "SELECT count(*) FROM sqlite_master WHERE name='configuration'")
            #expect(migrations == 2)
            #expect(tables == 0)
        }
    }

    @Test @MainActor func retryAfterTemporaryStorageErrorClearsAlert() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root)
        let session = Session(repository: LocalRepository(root: root))
        await session.load()
        #expect(!session.loaded)
        #expect(session.failure != nil)
        try FileManager.default.removeItem(at: root)
        await session.load()
        #expect(session.loaded)
        #expect(session.failure == nil)
        #expect(session.successfulWrites == 0)
    }
}
