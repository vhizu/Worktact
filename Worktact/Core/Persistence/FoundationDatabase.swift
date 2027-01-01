import Foundation
import GRDB

enum FoundationDatabase {
    static func prepare(_ queue: DatabaseQueue) throws {
        var migrations = DatabaseMigrator()
        migrations.registerMigration("foundation-v1") { db in
            try db.execute(sql: """
                CREATE TABLE profile (
                    id BLOB PRIMARY KEY NOT NULL, name TEXT NOT NULL CHECK(length(trim(name)) > 0),
                    notes TEXT NOT NULL, icon TEXT NOT NULL, color TEXT NOT NULL,
                    zone TEXT NOT NULL, currency TEXT, archived INTEGER NOT NULL CHECK(archived IN (0,1)),
                    revision INTEGER NOT NULL CHECK(revision > 0)
                );
                CREATE INDEX profiles_by_state ON profile(archived);
                CREATE TABLE configuration (
                    id INTEGER PRIMARY KEY CHECK(id = 1),
                    selected BLOB REFERENCES profile(id), preferred BLOB REFERENCES profile(id),
                    theme TEXT NOT NULL, accent TEXT NOT NULL, haptics INTEGER NOT NULL,
                    revision INTEGER NOT NULL CHECK(revision >= 0)
                );
                CREATE TABLE modulePreference (id TEXT PRIMARY KEY NOT NULL);
                CREATE TABLE cardLayout (
                    id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL UNIQUE, visible INTEGER NOT NULL
                );
                """)
            try save(FoundationState(), in: db, seeding: true)
        }
        migrations.registerMigration(TrackingSchema.name) { db in
            try TrackingSchema.install(in: db)
        }
        migrations.registerMigration(TrackingBudget.migration) { db in
            try TrackingBudget.install(in: db)
        }
        migrations.registerMigration(ModuleSchema.migration) { db in
            try ModuleSchema.install(in: db)
        }
        migrations.registerMigration(ProfileArchiveStore.migration) { db in
            try ProfileArchiveStore.install(in: db)
        }
        migrations.registerMigration(WorkspacePauseStore.migration) { db in
            try WorkspacePauseStore.install(in: db)
        }
        migrations.registerMigration(ModuleSchema.balanceMigration) { db in
            try ModuleSchema.installBalances(in: db)
        }
        migrations.registerMigration(ModuleSchema.factorMigration) { db in
            try ModuleSchema.installFactors(in: db)
        }
        migrations.registerMigration("calendar-view-v9") { db in
            try db.execute(sql: """
                CREATE TABLE calendarView (
                    configurationID INTEGER PRIMARY KEY CHECK(configurationID = 1)
                        REFERENCES configuration(id) ON DELETE CASCADE,
                    weekStart INTEGER NOT NULL CHECK(typeof(weekStart) = 'integer' AND weekStart BETWEEN 1 AND 7)
                );
                CREATE TABLE regionalView (
                    configurationID INTEGER PRIMARY KEY CHECK(configurationID = 1)
                        REFERENCES configuration(id) ON DELETE CASCADE,
                    formats TEXT NOT NULL CHECK(length(formats) BETWEEN 1 AND 63)
                );
                """)
        }
        try queue.read { db in
            if try db.tableExists("grdb_migrations") {
                let ids = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
                // GRDB can create an empty ledger before the first migration rolls back.
                let known = ["foundation-v1", TrackingSchema.name, TrackingBudget.migration, ModuleSchema.migration,
                             ProfileArchiveStore.migration, WorkspacePauseStore.migration, ModuleSchema.balanceMigration,
                             ModuleSchema.factorMigration, "calendar-view-v9"]
                guard ids == Array(known.prefix(ids.count)) else { throw StoreFailure.unsupported }
            }
        }
        try migrations.migrate(queue)
        try queue.read { db in
            guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok",
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil
            else { throw StoreFailure.damaged }
        }
    }

    static func read(_ db: Database) throws -> FoundationState {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM configuration WHERE id = 1"),
              let theme = Theme(rawValue: try row.decode(forColumn: "theme")),
              let accent = Accent(rawValue: try row.decode(forColumn: "accent"))
        else { throw StoreFailure.damaged }

        let modules = try String.fetchAll(db, sql: "SELECT id FROM modulePreference").map {
            guard let module = Module(rawValue: $0) else { throw StoreFailure.damaged }
            return module
        }
        let cards = try Row.fetchAll(db, sql: "SELECT * FROM cardLayout ORDER BY position").map { card in
            guard let id = TodayCard(rawValue: try card.decode(forColumn: "id")) else { throw StoreFailure.damaged }
            return CardPlacement(id: id, visible: try card.decode(forColumn: "visible"))
        }
        var settings = Preferences(theme: theme, accent: accent, haptics: try row.decode(forColumn: "haptics"),
                                   modules: Set(modules), cards: cards)
        if let number = try Int.fetchOne(db, sql: "SELECT weekStart FROM calendarView WHERE configurationID=1") {
            guard let day = WeekStart(rawValue: number) else { throw StoreFailure.damaged }
            settings.weekStart = day
        }
        if let raw = try String.fetchOne(db, sql: "SELECT formats FROM regionalView WHERE configurationID=1") {
            let value = RegionalPreferences(stored: raw)
            guard !raw.isEmpty, value.stored == raw else { throw StoreFailure.damaged }
            settings.formats = value
        }
        let profiles = try WorkProfile.fetchAll(db, sql: "SELECT * FROM profile ORDER BY rowid")
        let state = FoundationState(profiles: profiles, selected: try row.decode(forColumn: "selected"),
                                    preferred: try row.decode(forColumn: "preferred"), preferences: settings,
                                    revision: try row.decode(forColumn: "revision"),
                                    archiveGaps: try ProfileArchiveStore.read(db),
                                    workspacePauses: try WorkspacePauseStore.read(db))
        try state.validate()
        return state
    }

    static func save(_ state: FoundationState, in db: Database, replacing: Bool = false,
                     seeding: Bool = false) throws {
        try state.validate()
        if replacing {
            try db.execute(sql: "DELETE FROM configuration; DELETE FROM profile")
        }
        for profile in state.profiles { try profile.save(db) }
        // The v1 seed has no profiles and runs before the history table exists.
        if !state.profiles.isEmpty { try ProfileArchiveStore.save(state.archiveGaps, in: db) }
        let prefs = state.preferences
        try db.execute(sql: """
            INSERT INTO configuration(id, selected, preferred, theme, accent, haptics, revision)
            VALUES (1, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET selected=excluded.selected, preferred=excluded.preferred,
                theme=excluded.theme, accent=excluded.accent, haptics=excluded.haptics, revision=excluded.revision
            """, arguments: [state.selected, state.preferred, prefs.theme.rawValue, prefs.accent.rawValue,
                             prefs.haptics, state.revision])
        if !seeding {
            try db.execute(sql: "DELETE FROM calendarView; DELETE FROM regionalView")
            if let formats = prefs.displayFormats {
                try db.execute(sql: "INSERT INTO regionalView VALUES (1, ?)", arguments: [formats.stored])
            }
            if let day = prefs.weekStart {
                try db.execute(sql: "INSERT INTO calendarView VALUES (1, ?)", arguments: [day.rawValue])
            }
        }
        if state.workspacePauses != nil || state.revision > 0 {
            try WorkspacePauseStore.save(state.workspacePauses ?? [], in: db)
        }
        try db.execute(sql: "DELETE FROM modulePreference; DELETE FROM cardLayout")
        for module in prefs.modules {
            try db.execute(sql: "INSERT INTO modulePreference VALUES (?)", arguments: [module.rawValue])
        }
        for (position, card) in prefs.cards.enumerated() {
            try db.execute(sql: "INSERT INTO cardLayout VALUES (?, ?, ?)",
                           arguments: [card.id.rawValue, position, card.visible])
        }
    }
}

extension WorkProfile: FetchableRecord, PersistableRecord {
    static var databaseTableName: String { "profile" }
}
