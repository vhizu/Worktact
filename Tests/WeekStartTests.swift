import Foundation
import Testing
import SQLite3
@testable import Worktact

struct WeekStartTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func sql(_ text: String) throws -> Int32 {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(root.appending(path: "work.sqlite").path, &db) == SQLITE_OK)
        return sqlite3_exec(db, text, nil, nil, nil)
    }

    @Test func columnOrderPreservesTheCalendarAndAllSevenDayNames() throws {
        for code in ["ru_RU", "en_US", "en_GB"] {
            let locale = Locale(identifier: code)
            for first in 1...7 {
                var base = Calendar(identifier: .gregorian)
                base.locale = locale
                base.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
                base.firstWeekday = first
                var prefs = Preferences()
                #expect(prefs.displayCalendar(base) == base)
                for chosen in WeekStart.allCases {
                    prefs.weekStart = chosen
                    let display = prefs.displayCalendar(base)
                    #expect(base.firstWeekday == first)
                    #expect(display.firstWeekday == chosen.rawValue)
                    #expect(display.timeZone == base.timeZone)
                    #expect(display.locale == base.locale)
                    let days = WeekStart.choices(in: display)
                    #expect(days.count == 7)
                    #expect(Set(days) == Set(WeekStart.allCases))
                    for (index, value) in days.enumerated() {
                        #expect(value.rawValue == (chosen.rawValue - 1 + index) % 7 + 1)
                        #expect(value.name(in: locale) == base.standaloneWeekdaySymbols[value.rawValue - 1])
                    }
                }
            }
        }
    }

    @Test func weekPreferenceRoundTripsWithoutChangingProfileOrCardVisibility() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = LocalRepository(root: root)
        let state = try await original.open()
        var saved = try await original.commit(.save(WorkProfile(name: "Sample", zone: "UTC")), revision: state.revision)
        let legacy = try await original.export()
        let initial = saved
        for day in WeekStart.allCases {
            var prefs = saved.preferences
            prefs.weekStart = day
            saved = try await original.commit(.configure(prefs), revision: saved.revision)
            let next = LocalRepository(root: root)
            let reopened = try await next.open()
            #expect(reopened == saved)
            #expect(reopened.profiles == initial.profiles)
            #expect(reopened.preferences.cards == initial.preferences.cards)
            let copy = try await next.export()
            let preview = try await next.preview(copy)
            #expect(preview == saved)
            let reset = try await next.restore(legacy, revision: saved.revision)
            #expect(reset.preferences == initial.preferences)
            saved = try await next.restore(copy, revision: reset.revision)
            #expect(saved.preferences.weekStart == day)
        }
        var prefs = saved.preferences
        prefs.weekStart = nil
        let cleared = try await original.commit(.configure(prefs), revision: saved.revision)
        let reread = try await LocalRepository(root: root).open()
        #expect(cleared == reread)
        #expect(reread.preferences == initial.preferences)
    }

    @Test func legacyWeekArchiveAndExplicitOverrideHaveDistinctSchemas() throws {
        for start: WeekStart? in [nil, .tuesday] {
            var state = FoundationState()
            state.preferences.weekStart = start
            let data = try FoundationArchive.encode(state)
            var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let schema = try #require(raw["schema"] as? Int)
            #expect(schema == (start == nil ? 1 : 2))
            #expect(try FoundationArchive.decode(data) == state)
            for bad in [3, schema == 2 ? 1 : 2] {
                raw["schema"] = bad
                let unsupported = try JSONSerialization.data(withJSONObject: raw)
                #expect(throws: StoreFailure.unsupported) { try FoundationArchive.decode(unsupported) }
            }
        }
    }

    @Test func damagedWeekSnapshotIsReplacedOnlyForKnownEnvelopes() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Example", zone: "UTC")))
        state.preferences.weekStart = .friday
        let original = try FoundationArchive.encode(state)
        let files = SnapshotFiles(directory: root)
        try files.protect(original)
        try files.protect(original, kind: .automatic)
        let before = try files.list()
        let automatic = try #require(before.first { $0.kind == .automatic })
        let manual = try #require(before.first { $0.kind != .automatic })
        let path = root.appending(path: "Automatic-\(automatic.id.uuidString).worktact")
        var payload = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        payload["digest"] = Data(repeating: 0, count: 32).base64EncodedString()
        payload["extra"] = true
        let newer = try JSONSerialization.data(withJSONObject: payload)
        try newer.write(to: path)
        #expect(throws: StoreFailure.unsupported) { try files.rotate(state, now: .now) }
        #expect(try Data(contentsOf: path) == newer)
        payload.removeValue(forKey: "extra")
        let broken = try JSONSerialization.data(withJSONObject: payload)
        try broken.write(to: path)
        #expect(throws: StoreFailure.damaged) { try FoundationArchive.decode(broken) }
        #expect(throws: StoreFailure.invalid) {
            try files.rotate(revision: state.revision, now: .now) { throw StoreFailure.invalid }
        }
        #expect(try Data(contentsOf: path) == broken)
        try files.rotate(state, now: .now)
        let after = try files.list()
        let current = try #require(after.first { $0.kind == .automatic })
        #expect(after.count == 2 && current.id != automatic.id)
        #expect(try FoundationArchive.decode(files.read(current)) == state)
        #expect(try files.read(manual) == original)
    }

    @Test func failedNinthMigrationLeavesEarlierConfigurationRecoverable() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let initial = try await store.open()
        var prefs = initial.preferences
        prefs.theme = .dark
        let previous = try await store.commit(.configure(prefs), revision: initial.revision)
        let legacy = """
            DROP TABLE regionalView;
            DROP TABLE calendarView;
            DELETE FROM grdb_migrations WHERE identifier='calendar-view-v9';
            CREATE VIEW calendarView AS SELECT 1;
            """
        try #require(try sql(legacy) == SQLITE_OK)
        let retry = LocalRepository(root: root)
        await #expect(throws: (any Error).self) { try await retry.open() }
        try #require(try sql("DROP VIEW calendarView") == SQLITE_OK)
        let opened = try await retry.open()
        #expect(opened == previous)
        for value in ["0", "8", "1.5", "NULL", "'invalid'"] {
            #expect(try sql("INSERT INTO calendarView VALUES (1, " + value + ")") == SQLITE_CONSTRAINT)
        }
        #expect(try sql("INSERT INTO calendarView VALUES (2, 1)") == SQLITE_CONSTRAINT)
        #expect(try await retry.open() == previous)
    }
}
