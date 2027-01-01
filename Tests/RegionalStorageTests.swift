import Foundation
import SQLite3
import Testing
@testable import Worktact

struct RegionalStorageTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func regionalOptionsSurviveBackupRestoreWithoutChangingWorkData() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let start = try await store.open()
        var profile = WorkProfile(name: "Sample", zone: "Asia/Tokyo")
        profile.currency = "EUR"
        var state = try await store.commit(.save(profile), revision: start.revision)
        let initial = state
        let legacy = try await store.export()
        var prefs = state.preferences
        prefs.hideTodayEarnings = true
        prefs.weekStart = .wednesday
        for order in RegionalPreferences.DateOrder.allCases {
            for clock in RegionalPreferences.Clock.allCases {
                for units in RegionalPreferences.Units.allCases {
                    var value = RegionalPreferences()
                    value.order = order
                    value.clock = clock
                    value.units = units
                    prefs.formats = value
                    if prefs != state.preferences {
                        state = try await store.commit(.configure(prefs), revision: state.revision)
                    }
                    let reopened = try await LocalRepository(root: root).open()
                    #expect(reopened.preferences == prefs)
                    #expect(reopened.preferences.formats == value)
                    #expect(reopened.profiles == initial.profiles)
                    let copy = try await store.export()
                    #expect(try await store.preview(copy) == reopened)
                }
            }
        }
        let latest = try await store.export()
        let early = try await store.restore(legacy, revision: state.revision)
        #expect(early.preferences == initial.preferences)
        let restored = try await store.restore(latest, revision: early.revision)
        #expect(restored.preferences == prefs)
        #expect(restored.preferences.hideTodayEarnings)
        #expect(restored.profiles == initial.profiles)
        let again = try await store.restore(latest, revision: restored.revision)
        #expect(again == restored)
    }

    @Test func customFormatsRequireAVersionedEnvelopeEvenWithoutWeekOverride() throws {
        var state = FoundationState()
        var prefs = RegionalPreferences()
        prefs.clock = .twentyFour
        state.preferences.formats = prefs
        #expect(state.preferences.weekStart == nil)
        let data = try FoundationArchive.encode(state)
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["schema"] as? Int == 2)
        #expect(try FoundationArchive.decode(data) == state)
        fields["schema"] = 1
        let downgraded = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: StoreFailure.unsupported) { try FoundationArchive.decode(downgraded) }
        state.preferences.formats = RegionalPreferences()
        #expect(state.preferences.displayFormats == nil)
        let reset = try FoundationArchive.encode(state)
        let original = try #require(JSONSerialization.jsonObject(with: reset) as? [String: Any])
        #expect(original["schema"] as? Int == 1)
        state.preferences.displayFormats = RegionalPreferences()
        #expect(throws: StoreFailure.invalid) { try state.validate() }
    }

    @Test func unreadableFormatSettingFailsClosedInsteadOfOverwritingTheChoice() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let start = try await store.open()
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(root.appending(path: "work.sqlite").path, &db) == SQLITE_OK)
        for raw in ["v2.dayFirst.twelve.metric", "v1.system.system.system", "v1.yearFirst.twelve.unknown"] {
            let sql = "INSERT INTO regionalView VALUES (1, '" + raw + "')"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            await #expect(throws: StoreFailure.damaged) { try await LocalRepository(root: root).open() }
            try #require(sqlite3_exec(db, "DELETE FROM regionalView", nil, nil, nil) == SQLITE_OK)
            #expect(sqlite3_changes(db) == 1)
            #expect(try await store.open() == start)
        }
    }
}
