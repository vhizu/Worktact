import Foundation
import Testing
@testable import Worktact

struct StorageTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func freshInstallRestartAndArchive() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let initial = try await store.open()
        #expect(initial == FoundationState())
        let a = WorkProfile(name: "Sample A", zone: "UTC")
        let b = WorkProfile(name: "Sample B", zone: "Europe/Paris")
        _ = try await store.commit(.save(a), revision: 0)
        let both = try await store.commit(.save(b), revision: 1)
        #expect(both.selected == b.id && both.preferred == a.id)
        let archived = try await store.commit(.archive(a.id, true), revision: 2)
        #expect(archived.active.map(\.id) == [b.id])
        #expect(archived.preferred == b.id)
        _ = try await store.commit(.archive(b.id, true), revision: 3)
        let reopened = try await LocalRepository(root: root).open()
        #expect(reopened.selected == nil && reopened.profiles.count == 2)
        let restored = try await store.commit(.archive(a.id, false), revision: 4)
        #expect(restored.current?.name == "Sample A" && restored.preferred == a.id)
    }

    @Test func preferencesSurviveDisabledModules() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        var profile = WorkProfile(name: "Example")
        profile.currency = "EUR"
        let base = try await store.commit(.save(profile), revision: 0)
        var prefs = base.preferences
        prefs.modules = Set(Module.allCases)
        prefs.theme = .dark
        prefs.cards.reverse()
        prefs.cards[1].visible = false
        let enabled = try await store.commit(.configure(prefs), revision: 1)
        prefs.modules = []
        _ = try await store.commit(.configure(prefs), revision: 2)
        let hidden = try await LocalRepository(root: root).open()
        #expect(hidden.preferences.availableCards.allSatisfy { $0.id.module == nil })
        #expect(hidden.current?.currency == "EUR")
        #expect(hidden.preferences == prefs)
        let reenabled = try await store.commit(.configure(enabled.preferences), revision: 3)
        #expect(reenabled.preferences == enabled.preferences)
        #expect(reenabled.profiles == base.profiles)
    }

    @Test func rejectedWritesKeepOriginal() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let saved = try await store.commit(.save(WorkProfile(name: "Synthetic")), revision: 0)
        await #expect(throws: StoreFailure.invalid) {
            try await store.commit(.save(WorkProfile(name: "   ")), revision: 1)
        }
        await #expect(throws: StoreFailure.stale) {
            try await store.commit(.configure(Preferences()), revision: 0)
        }
        let read = try await store.open()
        #expect(read == saved)
    }

    @Test func archivePreviewIdempotenceAndProtection() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let before = try await store.commit(.save(WorkProfile(name: "A")), revision: 0)
        let data = try await store.export()
        let after = try await store.commit(.save(WorkProfile(name: "B")), revision: 1)
        let preview = try await store.preview(data)
        #expect(before == preview)
        let unchanged = try await store.open()
        #expect(unchanged == after)
        let back = try await store.restore(data, revision: 2)
        #expect(back.profiles == before.profiles && back.revision == 3)
        let again = try await store.restore(data, revision: 3)
        #expect(back == again)
        let files = try FileManager.default.contentsOfDirectory(at: root.appending(path: "Snapshots"),
                                                               includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let url = try #require(files.first)
        let protected = try FoundationArchive.decode(Data(contentsOf: url))
        #expect(protected == after)
        let listed = try await store.snapshots()
        let local = try #require(listed.first)
        let recovered = try await store.restore(store.data(for: local), revision: 3)
        #expect(recovered.profiles == after.profiles)
        #expect(recovered.preferences == after.preferences)
    }

    @Test func failBeforeLosingAbilityToBackUp() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        let original = try await store.open()
        var large = WorkProfile(name: "Large")
        large.notes = String(repeating: "x", count: 13 * 1024 * 1024)
        let write = FoundationChange.save(large)
        await #expect(throws: StoreFailure.tooLarge) {
            try await store.commit(write, revision: 0)
        }
        let after = try await store.open()
        #expect(after == original)
    }

    @Test func damagedRecentCopyIsReplacedByCurrentDataWithoutWaitingADay() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = LocalRepository(root: root)
        _ = try await initial.open()
        var state = try await initial.commit(.save(WorkProfile(name: "Sample A")), revision: 0)
        let directory = root.appending(path: "Snapshots")
        let files = SnapshotFiles(directory: directory)
        let manual = directory.appending(path: "Manual.worktact")
        let origin = try await initial.export()
        try files.protect(origin)
        try origin.write(to: manual)
        try await initial.maintainBackups()
        let safety = try #require(try files.list().first { $0.kind == .safety })
        for size in [0, 7, -1] {
            let previous = try #require(try files.list().first { $0.kind == .automatic })
            let path = directory.appending(path: "Automatic-\(previous.id.uuidString).worktact")
            var data = try Data(contentsOf: path)
            if size < 0 { data[data.startIndex] ^= 1 }
            else { data = Data(data.prefix(size)) }
            try data.write(to: path)
            state = try await initial.commit(.save(WorkProfile(name: "Sample B")), revision: state.revision)
            let current = LocalRepository(root: root)
            try await current.maintainBackups()
            let after = try await current.snapshots()
            let replacement = try #require(after.first { $0.kind == .automatic })
            #expect(after.count == 2 && after.contains(safety))
            #expect(previous.id != replacement.id)
            let bytes = try await current.data(for: replacement)
            let recovered = try await current.report(bytes)
            #expect(recovered.state == state)
            #expect(try files.read(safety) == origin)
            #expect(try Data(contentsOf: manual) == origin)
            try await current.maintainBackups()
            try await current.maintainBackups()
            let sameDay = try await current.snapshots()
            #expect(sameDay.count == 2 && sameDay.contains(replacement))
        }
    }

    @Test func transientReadsAndFailedRecoveryKeepEveryPreviousFile() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Sample")))
        let valid = try FoundationArchive.encode(state)
        let files = SnapshotFiles(directory: root)
        try files.protect(valid)
        try files.protect(valid, kind: .automatic)
        let before = try files.list()
        let unreadable = SnapshotFiles(directory: root) { _ in throw CocoaError(.fileReadNoPermission) }
        #expect(throws: CocoaError.self) {
            try unreadable.rotate(revision: state.revision, now: .now) {
                Issue.record("An I/O error cannot authorize removal")
                return valid
            }
        }
        let automatic = try #require(before.first { $0.kind == .automatic })
        let path = root.appending(path: "Automatic-\(automatic.id.uuidString).worktact")
        let future = Data("Worktact\nformat=4\nschema=5\nexample".utf8)
        try future.write(to: path)
        #expect(throws: StoreFailure.unsupported) { try files.rotate(state, now: .now) }
        #expect(try Data(contentsOf: path) == future)
        #expect(Set(try files.list().map(\.id)) == Set(before.map(\.id)))
        var extended = try #require(try JSONSerialization.jsonObject(with: valid) as? [String: Any])
        extended["schemaExtension"] = "Sample"
        for (version, schema) in [(2, 1), (1, 2), (2, 2)] {
            extended["version"] = version
            extended["schema"] = schema
            let newer = try JSONSerialization.data(withJSONObject: extended)
            try newer.write(to: path)
            #expect(throws: StoreFailure.unsupported) { try files.rotate(state, now: .now) }
            #expect(try Data(contentsOf: path) == newer)
            #expect(Set(try files.list().map(\.id)) == Set(before.map(\.id)))
        }
        extended["version"] = "next"
        let alternate = try JSONSerialization.data(withJSONObject: extended)
        try alternate.write(to: path)
        #expect(throws: StoreFailure.unsupported) { try files.rotate(state, now: .now) }
        #expect(try Data(contentsOf: path) == alternate)
        let partial = Data(valid.prefix(7))
        try partial.write(to: path)
        let failed = SnapshotFiles(directory: root) { path in
            if path.pathExtension == "pending" { return Data() }
            return try Data(contentsOf: path)
        }
        #expect(throws: StoreFailure.damaged) { try failed.rotate(state, now: .now) }
        #expect(throws: StoreFailure.stale) {
            try files.rotate(revision: state.revision, now: .now) { throw StoreFailure.stale }
        }
        #expect(throws: StoreFailure.invalid) {
            try files.rotate(revision: state.revision, now: .now,
                             validateForCleanup: { _ in throw StoreFailure.invalid }) { valid }
        }
        #expect(try Data(contentsOf: path) == partial)
        #expect(Set(try files.list().map(\.id)) == Set(before.map(\.id)))
        try files.rotate(state, now: .now)
        let renewed = try #require(try files.list().first { $0.kind == .automatic })
        #expect(renewed.id != automatic.id)
        #expect(try FoundationArchive.decode(files.read(renewed)) == state)
    }

    @Test @MainActor func unreadableBackupListIsClearedUntilRetrySucceeds() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        _ = try await store.commit(.save(WorkProfile(name: "Sample")), revision: 0)
        let session = Session(repository: store)
        await session.load()
        let first = try #require(session.localCopies.first)
        let directory = root.appending(path: "Snapshots")
        let held = root.appending(path: "Held")
        let manager = FileManager.default
        try manager.moveItem(at: directory, to: held)
        try Data([1]).write(to: directory, options: .withoutOverwriting)
        await session.refreshCopies()
        #expect(session.backupIssue && session.backupListUnavailable)
        #expect(session.localCopies.isEmpty && !session.refreshingCopies)
        try manager.removeItem(at: directory)
        try manager.moveItem(at: held, to: directory)
        await session.refreshCopies()
        #expect(!session.backupIssue && !session.backupListUnavailable)
        #expect(session.localCopies == [first] && !session.refreshingCopies)
    }

    @Test @MainActor func validChecksumCannotClearARejectedPreview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let state = try await store.commit(.save(WorkProfile(name: "Sample")), revision: 0)
        let original = try await store.export()
        // A fresh profile can have no persisted tracking rows. Explicitly
        // supply its policy to an archive that has no corresponding owner.
        let projection = try await store.refreshTracking()
        let policy = try #require(projection.snapshot.policies.values.first)
        let mismatched = try WorkArchive.encode(FoundationState()) { append in
            try append(.policy(policy))
        }
        var reader = try WorkArchive(data: mismatched)
        let firstRecord = try reader.next()
        try #require(firstRecord == .policy(policy))
        let directory = root.appending(path: "Snapshots")
        let files = SnapshotFiles(directory: directory)
        try files.protect(mismatched, kind: .automatic)
        let copy = try #require(try files.list().first)
        let session = Session(repository: store)
        await session.load()
        await session.inspect(copy)
        #expect(session.incoming == nil && session.failure != nil && session.backupIssue)
        await session.refreshCopies()
        #expect(session.backupIssue && session.rejectedCopies.contains(copy.id))
        #expect(try files.read(copy) == mismatched)
        #expect(session.state == state)
        let path = directory.appending(path: "Automatic-\(copy.id.uuidString).worktact")
        try original.write(to: path)
        session.failure = nil
        await session.inspect(copy)
        #expect(session.incoming?.report.state == state && session.failure == nil)
        #expect(!session.backupIssue && session.rejectedCopies.isEmpty)
        session.incoming = nil
        try mismatched.write(to: path)
        await session.inspect(copy)
        #expect(session.incoming == nil && session.backupIssue)
        try original.write(to: path)
        await session.refreshCopies()
        #expect(!session.backupIssue && session.rejectedCopies.isEmpty)
        let ready = try #require(session.localCopies.first)
        await session.inspect(ready)
        #expect(session.incoming?.report.state == state)
    }

    @Test func cleanupRecognizesOnlyReservedStagingFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SnapshotFiles(directory: root)
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Sample")))
        try files.protect(state)
        let safety = try #require(try files.list().first)
        let id = UUID().uuidString
        let abandoned = root.appending(path: ".Worktact-\(id).pending")
        let folder = root.appending(path: ".Worktact-\(UUID().uuidString).pending")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let sample = Data([1, 2, 3])
        let names = [".\(id).pending", ".Worktact-\(id).pending.keep", ".Worktact-other.pending", "Manual.worktact"]
        for name in names { try sample.write(to: root.appending(path: name)) }
        try sample.write(to: abandoned)
        try files.rotate(FoundationState(), now: .now)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        for name in names { #expect(try Data(contentsOf: root.appending(path: name)) == sample) }
        #expect(try files.list() == [safety])
    }

    @Test func rotationRetainsSevenAndNeverRemovesProtection() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Synthetic")))
        let files = SnapshotFiles(directory: root)
        try files.protect(state)
        try files.rotate(state, now: .now)
        try files.rotate(state, now: .now)
        let sameDay = try files.list()
        #expect(sameDay.count == 2)
        for _ in 0..<10 { try files.rotate(state, now: .distantFuture) }
        let all = try files.list()
        #expect(all.filter { $0.kind == .safety }.count == 1)
        #expect(all.filter { $0.kind == .automatic }.count == 7)
    }

    @Test func failedReadBackCannotPublishAnArchiveOrDelayRetry() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Synthetic")))
        let files = SnapshotFiles(directory: root)
        try files.protect(state)
        let original = try files.list()
        let manual = root.appending(path: "Manual.worktact")
        let data = try FoundationArchive.encode(state)
        try data.write(to: manual)
        let manager = FileManager.default
        let before = try Set(manager.contentsOfDirectory(atPath: root.path))
        for unreadable in [false, true] {
            let failed = SnapshotFiles(directory: root) { pending in
                #expect(try Data(contentsOf: pending) == data)
                #expect(try files.list() == original)
                if unreadable { throw StoreFailure.invalid }
                return Data(data.dropLast())
            }
            let failure: StoreFailure = unreadable ? .invalid : .damaged
            #expect(throws: failure) { try failed.rotate(revision: state.revision, now: .now) { data } }
            #expect(throws: failure) { try failed.protect(data) }
            #expect(try files.list() == original)
            #expect(try Set(manager.contentsOfDirectory(atPath: root.path)) == before)
            #expect(try Data(contentsOf: manual) == data)
        }
        try files.rotate(state, now: .now)
        let snapshots = try files.list()
        let saved = try #require(snapshots.first { $0.kind == .automatic })
        #expect(snapshots.count == 2)
        #expect(try FoundationArchive.decode(files.read(saved)) == state)
    }

    @Test func retryPrunesOnlyAfterRevalidatingTheLastSuccessfulWrite() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let state = try await store.commit(.save(WorkProfile(name: "Synthetic")), revision: 0)
        let files = SnapshotFiles(directory: root.appending(path: "Snapshots"))
        let archive = try await store.export()
        try files.protect(archive)
        for _ in 0..<9 { try files.protect(archive, kind: .automatic) }
        let manual = files.directory.appending(path: "Manual.worktact")
        try archive.write(to: manual)
        let before = try files.list()
        let safety = try #require(before.first { $0.kind == .safety })
        var checks = 0
        #expect(throws: StoreFailure.damaged) {
            try files.rotate(revision: state.revision, now: .now, validateForCleanup: { data in
                checks += 1
                #expect(data == archive)
                throw StoreFailure.damaged
            }) {
                Issue.record("Unexpected export during cleanup")
                return archive
            }
        }
        #expect(checks == 1)
        #expect(Set(try files.list().map(\.id)) == Set(before.map(\.id)))
        try await store.maintainBackups()
        let kept = try await store.snapshots()
        #expect(kept.count == 8 && kept.contains(safety))
        #expect(kept.allSatisfy { before.contains($0) })
        #expect(try Data(contentsOf: manual) == archive)
        try await store.maintainBackups()
        let stable = try await store.snapshots()
        #expect(Set(stable.map(\.id)) == Set(kept.map(\.id)))
    }

    @Test func dailyRotationSeparatesSafetyAndSkewedDatesAtExactBoundaries() throws {
        let clock = Date(timeIntervalSinceReferenceDate: 1_000_000)
        func copy(_ seconds: TimeInterval, kind: LocalSnapshot.Kind = .automatic) -> LocalSnapshot {
            .init(id: UUID(), kind: kind, created: clock.addingTimeInterval(seconds))
        }
        let skewed = (1...8).map { copy(Double($0) * 86400) }
        let protected = [copy(1, kind: .safety), copy(-864000, kind: .safety)]
        let mixed = skewed + protected
        for delay in [60.0, 0, -86399.999] {
            #expect(try SnapshotFiles.rotation(among: mixed + [copy(delay)], at: clock) == nil)
        }
        for delay in [60.001, -86400, -86401] {
            #expect(try SnapshotFiles.rotation(among: [copy(delay)], at: clock) == [])
        }
        let recent = (1...7).map { copy(Double($0) * -86400) }
        let history = mixed + recent
        let outdated = try #require(try SnapshotFiles.rotation(among: history, at: clock))
        #expect(Set(outdated.map(\.id)) == Set((skewed + recent.suffix(1)).map(\.id)))
        #expect(try SnapshotFiles.rotation(among: Array(history.reversed()), at: clock) == outdated)
        let tied = (0..<10).map { _ in copy(-100000) }
        let first = try #require(try SnapshotFiles.rotation(among: tied, at: clock))
        #expect(first.count == 4)
        #expect(try SnapshotFiles.rotation(among: Array(tied.reversed()), at: clock) == first)
        #expect(throws: StoreFailure.invalid) {
            try SnapshotFiles.rotation(among: history, at: Date(timeIntervalSinceReferenceDate: .nan))
        }
    }

    @Test func aClockCorrectionCannotSuppressDailyCopiesOrRotateAnUnverifiedSnapshot() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var state = FoundationState()
        try state.apply(.save(WorkProfile(name: "Synthetic")))
        let files = SnapshotFiles(directory: root)
        try files.protect(state)
        for _ in 0..<7 { try files.protect(state, kind: .automatic) }
        let manual = root.appending(path: "Manual.worktact")
        let original = try FoundationArchive.encode(state)
        try original.write(to: manual)
        let before = try files.list()
        let safety = try #require(before.first { $0.kind == .safety })
        let corrected = try #require(before.map(\.created).min()).addingTimeInterval(-30 * 86400)
        #expect(throws: StoreFailure.damaged) {
            try files.rotate(revision: state.revision, now: corrected) { throw StoreFailure.damaged }
        }
        #expect(Set(try files.list().map(\.id)) == Set(before.map(\.id)))
        try state.apply(.save(WorkProfile(name: "Synthetic B")))
        try files.rotate(state, now: corrected)
        let after = try files.list()
        let added = after.filter { !before.contains($0) }
        #expect(after.count == 8 && added.count == 1)
        #expect(after.contains(safety))
        #expect(try FoundationArchive.decode(files.read(safety)) == FoundationArchive.decode(original))
        #expect(try Data(contentsOf: manual) == original)
        let latest = try #require(added.first)
        #expect(latest.kind == .automatic)
        #expect(try FoundationArchive.decode(files.read(latest)) == state)
    }

    @Test func unknownCorruptOrInterruptedRestore() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root)
        _ = try await store.open()
        let empty = try await store.export()
        let base = try await store.commit(.save(WorkProfile(name: "Example")), revision: 0)
        var box = try #require(JSONSerialization.jsonObject(with: empty) as? [String: Any])
        box["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: box)
        box["version"] = 1
        box["digest"] = Data([1,2,3]).base64EncodedString()
        let corrupt = try JSONSerialization.data(withJSONObject: box)
        for bytes in [Data(empty.prefix(30)), future, corrupt, Data("{}".utf8)] {
            await #expect(throws: (any Error).self) { try await store.restore(bytes, revision: 1) }
        }
        try Data().write(to: root.appending(path: "Snapshots"))
        await #expect(throws: (any Error).self) { try await store.restore(empty, revision: 1) }
        let check = try await LocalRepository(root: root).open()
        #expect(check == base)
    }

    @Test func competingEditorsAndOldRestorePreviewCannotOverwriteChanges() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = LocalRepository(root: root)
        let second = LocalRepository(root: root)
        _ = try await first.open()
        let added = try await first.commit(.save(WorkProfile(name: "Sample")), revision: 0)
        let initial = try await second.open()
        let preview = try await second.export()
        var left = try #require(added.current)
        var right = try #require(initial.current)
        left.notes = String(repeating: "Тест 🌙 ", count: 256)
        right.name = "Other draft"
        let committed = try await first.commit(.save(left), revision: added.revision)
        let secondDraft = right
        await #expect(throws: StoreFailure.stale) {
            try await second.commit(.save(secondDraft), revision: initial.revision)
        }
        await #expect(throws: StoreFailure.stale) {
            try await second.commit(.save(secondDraft), revision: committed.revision)
        }
        await #expect(throws: StoreFailure.stale) {
            try await second.restore(preview, revision: initial.revision)
        }
        let reopened = try await second.open()
        #expect(reopened == committed)
        let copies = try await second.snapshots()
        #expect(copies.isEmpty)
    }

    @Test func restoreOnFreshInstallationRetainsSelectionAndArchivedProfiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = LocalRepository(root: root.appending(path: "Source"))
        _ = try await source.open()
        let a = WorkProfile(name: "A", zone: "Asia/Tokyo")
        let b = WorkProfile(name: "B", zone: "UTC")
        let c = WorkProfile(name: "C", zone: "America/New_York")
        for (revision, profile) in [a,b,c].enumerated() {
            _ = try await source.commit(.save(profile), revision: revision)
        }
        _ = try await source.commit(.archive(b.id, true), revision: 3)
        var settings = Preferences()
        settings.theme = .dark
        settings.modules = [.schedule, .workspace]
        settings.cards.reverse()
        let original = try await source.commit(.configure(settings), revision: 4)
        let bytes = try await source.export()
        let target = root.appending(path: "Target")
        let destination = LocalRepository(root: target)
        _ = try await destination.open()
        let restored = try await destination.restore(bytes, revision: 0)
        #expect(restored.profiles == original.profiles)
        #expect(restored.selected == c.id && restored.preferred == a.id)
        #expect(restored.preferences == original.preferences)
        let verified = try await LocalRepository(root: target).open()
        #expect(verified == restored)
        let safety = try await destination.snapshots()
        #expect(safety.count == 1)
        let backup = try #require(safety.first)
        let protected = try await destination.data(for: backup)
        let prior = try await destination.preview(protected)
        #expect(prior == FoundationState())
    }
}
