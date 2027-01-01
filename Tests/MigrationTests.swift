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
            #expect(count == 9)
            #expect(try integer(db, "SELECT COUNT(*) FROM payRemainder") == 0)
            #expect(try integer(db, "SELECT COUNT(*) FROM workspacePause") == 0)
            #expect(try integer(db, "SELECT COUNT(*) FROM profileArchiveGap") == 0)
            let modules = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name IN ('payDecision','workspaceRevision','workspacePhoto')")
            #expect(modules == 3)
            let diagnostic = Diagnostics(version: "1.0", build: "42", backupIssue: false)
            #expect(diagnostic.report.contains("\nschema=\(count)\n"))
            let installed = try integer(db, "SELECT count(*) FROM sqlite_master WHERE name='actualShift'")
            #expect(installed == 1)
        }
    }

    @Test func secondMigrationRetriesAfterConflictAndPreservesFirstSchema() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = WorkProfile(name: "Synthetic", zone: "UTC")
        let original = LocalRepository(root: root)
        _ = try await original.open()
        let saved = try await original.commit(.save(profile), revision: 0)
        try inspect { db in
            let sql = """
                DROP INDEX pay_history;
                DROP TABLE payFactorHead;
                DROP TABLE payRemainder;
                DROP TABLE workspacePause;
                DROP TABLE profileArchiveGap;
                DROP TABLE workspacePhotoLink;
                DROP TABLE workspacePhoto;
                DROP TABLE workspaceIdentity;
                DROP TABLE workspaceHead;
                DROP TABLE workspaceRevision;
                DROP TABLE payPosting;
                DROP TABLE payWindow;
                DROP TABLE payDecision;
                DROP TABLE trackingEvent;
                DROP TABLE breakSession;
                DROP TABLE actualShift;
                DROP TABLE scheduleException;
                DROP TABLE ruleVersion;
                DROP TABLE shiftTypeVersion;
                DROP TABLE trackingPolicy;
                DROP TABLE archiveSize;
                DROP TABLE archiveTotal;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('tracking-v2','archive-capacity-v3','pay-workspace-v4','profile-archives-v5','workspace-pauses-v6','pay-remainder-v7','pay-factor-heads-v8','calendar-view-v9');
                CREATE TABLE actualShift(test INTEGER);
                INSERT INTO actualShift VALUES(42);
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let partial = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name='trackingPolicy'")
            let marker = try integer(db, "SELECT test FROM actualShift")
            #expect(count == 1 && partial == 0 && marker == 42)
            try #require(sqlite3_exec(db, "DROP TABLE actualShift", nil, nil, nil) == SQLITE_OK)
        }
        let migrated = try await retry.open()
        #expect(migrated == saved)
        let projection = try await retry.refreshTracking()
        #expect(projection.state == saved && projection.snapshot.shifts.isEmpty)
    }

    @Test func fourthMigrationRollsBackAndRetriesWithoutChangingExistingProfilesOrShifts() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = LocalRepository(root: root)
        _ = try await original.open()
        let profile = WorkProfile(name: "A", zone: "UTC")
        let saved = try await original.commit(.save(profile), revision: 0)
        let snapshot = try await original.refreshTracking()
        let policy = try #require(snapshot.snapshot.policies[profile.id])
        let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: nil, until: nil))
        let active = try await original.perform(command, revision: saved.revision)
        try inspect { db in
            let sql = """
                DROP INDEX pay_history;
                DROP TABLE payFactorHead;
                DROP TABLE payRemainder;
                DROP TABLE workspacePause;
                DROP TABLE profileArchiveGap;
                DROP TABLE workspacePhotoLink;
                DROP TABLE workspacePhoto;
                DROP TABLE workspaceIdentity;
                DROP TABLE workspaceHead;
                DROP TABLE workspaceRevision;
                DROP TABLE payPosting;
                DROP TABLE payWindow;
                DROP TABLE payDecision;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('pay-workspace-v4','profile-archives-v5','workspace-pauses-v6','pay-remainder-v7','pay-factor-heads-v8','calendar-view-v9');
                CREATE TABLE workspacePhoto(test INTEGER);
                INSERT INTO workspacePhoto VALUES(24);
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let partial = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name='payDecision'")
            let marker = try integer(db, "SELECT test FROM workspacePhoto")
            #expect(count == 3 && partial == 0 && marker == 24)
            try #require(sqlite3_exec(db, "DROP TABLE workspacePhoto", nil, nil, nil) == SQLITE_OK)
        }
        let migrated = try await retry.open()
        let current = try await retry.refreshTracking()
        #expect(migrated == active.state)
        #expect(current.snapshot.shifts == active.snapshot.shifts)
        #expect(current.snapshot.shifts.count == 1)
    }

    @Test func fifthMigrationPreservesV4ArchiveStatusAndRetriesADDLConflict() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = LocalRepository(root: root)
        _ = try await original.open()
        let profile = WorkProfile(name: "Legacy", zone: "UTC")
        let saved = try await original.commit(.save(profile), revision: 0)
        var archived = try await original.commit(.archive(profile.id, true), revision: saved.revision)
        try inspect { db in
            let sql = """
                DROP INDEX pay_history;
                DROP TABLE payFactorHead;
                DROP TABLE payRemainder;
                DROP TABLE workspacePause;
                DROP TABLE profileArchiveGap;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('profile-archives-v5','workspace-pauses-v6','pay-remainder-v7','pay-factor-heads-v8','calendar-view-v9');
                CREATE TABLE profileArchiveGap(test INTEGER);
                INSERT INTO profileArchiveGap VALUES(37);
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let marker = try integer(db, "SELECT test FROM profileArchiveGap")
            #expect(count == 4 && marker == 37)
            try #require(sqlite3_exec(db, "DROP TABLE profileArchiveGap", nil, nil, nil) == SQLITE_OK)
        }
        archived.archiveGaps = nil
        let migrated = try await retry.open()
        #expect(migrated == archived)
        let active = try await retry.commit(.archive(profile.id, false), revision: migrated.revision)
        let gap = try #require(active.archiveGaps?[profile.id]?.first)
        #expect(gap.start == nil && gap.end != nil)
    }

    @Test func sixthMigrationRollsBackTriggersAndKeepsTheDisabledJournalUntilReactivation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = LocalRepository(root: root)
        _ = try await original.open()
        let profile = WorkProfile(name: "Inventory", zone: "UTC")
        let saved = try await original.commit(.save(profile), revision: 0)
        var settings = saved.preferences
        settings.modules.insert(.workspace)
        let active = try await original.commit(.configure(settings), revision: saved.revision)
        let id = UUID()
        let note = JournalDraft(occurred: Date(timeIntervalSinceReferenceDate: 0), zone: "UTC", title: "Sample")
        let written = try await original.saveWorkspace(.record(id: id, previous: nil, draft: note),
            owner: profile.id, generation: active.revision, staged: [:])
        var disabled = try await original.commit(.configure(saved.preferences), revision: written.snapshot.generation)
        disabled.workspacePauses = nil
        try inspect { db in
            // Simulate an installation that predates the global pause history.
            // The conflicting trigger must fail after the new table and first trigger were created.
            let sql = """
                DROP INDEX pay_history;
                DROP TABLE payFactorHead;
                DROP TABLE payRemainder;
                DROP TABLE workspacePause;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('workspace-pauses-v6','pay-remainder-v7','pay-factor-heads-v8','calendar-view-v9');
                CREATE TRIGGER workspace_pause_close BEFORE UPDATE ON configuration
                BEGIN SELECT RAISE(ABORT,'synthetic conflict'); END;
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let partial = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name IN ('workspacePause','workspace_pause_order')")
            let records = try integer(db, "SELECT COUNT(*) FROM workspaceRevision")
            #expect(count == 5 && partial == 0 && records == 1)
            try #require(sqlite3_exec(db, "DROP TRIGGER workspace_pause_close", nil, nil, nil) == SQLITE_OK)
        }
        let migrated = try await retry.open()
        #expect(migrated == disabled)
        await #expect(throws: TrackingIssue.disabled) { try await retry.workspace(profile.id) }
        let again = try await retry.commit(.configure(settings), revision: migrated.revision)
        let gap = try #require(again.workspacePauses?.first)
        #expect(again.workspacePauses?.count == 1 && gap.start == nil && gap.end != nil)
        let reopened = LocalRepository(root: root)
        let after = try await reopened.open()
        #expect(after == again)
        let page = try await reopened.journal(JournalQuery(profile: profile.id), after: nil, generation: after.revision)
        #expect(page.records.map(\.id) == [id] && page.records.first?.draft == note)
    }

    @Test func seventhMigrationRebuildsPartialReceiptsAndRollsBackIndexConflict() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = LocalRepository(root: root)
        let initial = try await source.open()
        var owner = WorkProfile(name: "Test", zone: "UTC")
        owner.currency = "EUR"
        let created = try await source.commit(.save(owner), revision: initial.revision)
        var settings = created.preferences
        settings.modules.insert(.earnings)
        _ = try await source.commit(.configure(settings), revision: created.revision)
        let initialPage = try await source.payPage(owner.id, request: .init())
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: owner.id, recorded: initialPage.now,
                             entry: .calendar(calendar, credit: .beginning))
        _ = try await source.savePay(start, expected: initialPage.revision)
        let page = try await source.payPage(owner.id, request: .init())
        let bucket = try #require(page.window.bucket)
        let cash = try PayMoney(amount: PayNumber("100.25"), currency: bucket.currency)
        let payment = try PaySettlement.Payment(id: UUID(), amount: cash, allocations: [bucket.id: PayNumber("80")])
        let event = try page.receipt(payment, received: page.now, purpose: "Test", recorded: page.now)
        let ready = try await source.savePay(event, expected: page.revision)
        try inspect { db in
            let sql = """
                DROP TABLE payFactorHead;
                DROP TABLE payRemainder;
                DROP INDEX pay_history;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('pay-remainder-v7','pay-factor-heads-v8','calendar-view-v9');
                CREATE INDEX pay_history ON payDecision(recorded);
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let partial = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name='payRemainder'")
            let receipts = try integer(db, "SELECT COUNT(*) FROM payDecision WHERE kind='receipt'")
            #expect(count == 6 && partial == 0 && receipts == 1)
            try #require(sqlite3_exec(db, "DROP INDEX pay_history", nil, nil, nil) == SQLITE_OK)
        }
        let migrated = try await retry.open()
        #expect(migrated == ready)
        let checked = try await retry.payPage(owner.id, request: .init(day: bucket.first))
        let settlement = try checked.projection().actual.settlement
        #expect(settlement.unallocated.amount.decimal == Decimal(2025) / 100)
        #expect(settlement.paid.amount.decimal == 80)
        _ = try await retry.export()
    }

    @Test func archiveCapacityRejectsWholeOperationBeforeOverrun() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = LocalRepository(root: root)
        _ = try await db.open()
        let profile = WorkProfile(name: "Sample", zone: "UTC")
        let state = try await db.commit(.save(profile), revision: 0)
        let result = try await db.refreshTracking()
        let policy = try #require(result.snapshot.policies[profile.id])
        try inspect { raw in
            let sql = "UPDATE archiveTotal SET bytes=\(TrackingBudget.limit - 1)"
            try #require(sqlite3_exec(raw, sql, nil, nil, nil) == SQLITE_OK)
        }
        let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: nil, until: nil))
        await #expect(throws: StoreFailure.tooLarge) { try await db.perform(command, revision: state.revision) }
        let unchanged = try await db.refreshTracking()
        #expect(unchanged.state == state && unchanged.snapshot.shifts.isEmpty)
        try inspect { raw in
            let events = try integer(raw, "SELECT COUNT(*) FROM trackingEvent")
            let reservations = try integer(raw, "SELECT COUNT(*) FROM archiveSize")
            #expect(events == 0 && reservations == 0)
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

    @Test func eighthMigrationRollsBackItsTableAndRetriesWithoutChangingTheProfile() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let initial = try await store.open()
        let owner = WorkProfile(name: "Test", zone: "UTC")
        let saved = try await store.commit(.save(owner), revision: initial.revision)
        try inspect { db in
            let sql = """
                DROP TABLE payFactorHead;
                DROP TABLE regionalView;
                DROP TABLE calendarView;
                DELETE FROM grdb_migrations WHERE identifier IN ('pay-factor-heads-v8','calendar-view-v9');
                CREATE INDEX pay_factor_units ON payDecision(recorded);
                """
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try inspect { db in
            let count = try integer(db, "SELECT COUNT(*) FROM grdb_migrations")
            let partial = try integer(db, "SELECT COUNT(*) FROM sqlite_master WHERE name='payFactorHead'")
            #expect(count == 7 && partial == 0)
            #expect(try integer(db, "SELECT COUNT(*) FROM profile") == 1)
            try #require(sqlite3_exec(db, "DROP INDEX pay_factor_units", nil, nil, nil) == SQLITE_OK)
        }
        let result = try await retry.open()
        #expect(result == saved)
        try inspect { db throws -> Void in
            #expect(try integer(db, "SELECT COUNT(*) FROM grdb_migrations") == 9)
            #expect(try integer(db, "SELECT COUNT(*) FROM payFactorHead") == 0)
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

    @Test @MainActor func dismissingBackupReleasesTheFullArchiveAndCannotReopenIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let first = try await store.commit(.save(WorkProfile(name: "Synthetic A")), revision: 0)
        let session = Session(repository: store)
        await session.load()
        await session.prepareExport()
        #expect(session.exporting)
        let original = try #require(session.exportFile)
        let preview = try await store.preview(original.data)
        #expect(preview == first)

        let second = try await store.commit(.save(WorkProfile(name: "Synthetic B")), revision: first.revision)
        await session.prepareExport()
        #expect(session.exportFile?.data == original.data)
        session.exporting = false
        #expect(!session.exporting)
        #expect(session.exportFile == nil)
        session.exporting = true
        #expect(!session.exporting)
        await session.prepareExport()
        let next = try #require(session.exportFile)
        let refreshed = try await store.preview(next.data)
        #expect(refreshed == second)
        session.exporting = false
        #expect(session.exportFile == nil)
        #expect(session.failure == nil)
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
