import Foundation
import GRDB

/// Screens use the database revision, which also invalidates a preview if a
/// shift, owner, or module setting changes. Ledger ordinals stay profile-local.
extension LocalRepository: PayStorage, WorkspaceStorage {
    private static func owner(_ id: UUID, in state: FoundationState, module: Module,
                              history: Bool = false) throws -> WorkProfile {
        guard state.preferences.modules.contains(module) else { throw TrackingIssue.disabled }
        guard let profile = state.profiles.first(where: { $0.id == id }), history || !profile.archived else {
            throw TrackingIssue.inactiveProfile
        }
        return profile
    }

    static func advance(_ state: FoundationState, in db: Database) throws -> FoundationState {
        try Task.checkCancellation()
        var updated = state
        updated.revision += 1
        try updated.validate()
        _ = try FoundationArchive.encode(updated)
        try db.execute(sql: "UPDATE configuration SET revision=? WHERE id=1", arguments: [updated.revision])
        return updated
    }

    func payPage(_ owner: UUID, request: PayRequest) throws -> PayPage {
        let instant = clock.now()
        let now = request.valuation ?? instant
        guard now <= instant, now.timeIntervalSinceReferenceDate.isFinite else { throw StoreFailure.invalid }
        return try access().read { db in
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(owner, in: state, module: .earnings, history: true)
            let book = try PayLedger(db: db).read(profile: owner)
            return try PayPage(profile: profile, book: book, workRevision: Int64(state.revision),
                               request: request, now: now, archiveGaps: state.archiveGaps?[owner] ?? []) { period in
                let reader = TrackingWriter(state: state, now: now, in: db, includingArchived: true)
                let page = try reader.page(for: [owner], range: period.range)
                return try page.earnings(profile: owner, coverage: period.coverage)
            }
        }
    }

    func savePay(_ event: PayEvent, expected: PayRevision) throws -> FoundationState {
        let workClock = clock
        return try access().write { db in
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(event.profile, in: state, module: .earnings)
            guard profile.id == expected.profile, profile.revision == expected.profileRevision,
                  expected.workRevision == Int64(state.revision) else { throw StoreFailure.stale }
            let ledger = PayLedger(db: db)
            let prior = try ledger.read(profile: profile.id)
            guard prior.history.last?.id == expected.lastEvent else { throw StoreFailure.stale }
            let saved = try ledger.insert(event, after: prior)
            let inserted = saved.history.count != prior.history.count
            var updated = state
            if inserted {
                try TrackingBudget.reserve(.module(.pay(event)), in: db)
                updated = try Self.advance(state, in: db)
            }
            // A queued save can cross the effective date. Roll back the same
            // transaction rather than implicitly turning it into a correction.
            let now = workClock.now()
            guard event.recorded <= now else { throw StoreFailure.stale }
            if inserted, case .change(let change) = event.entry {
                do { try prior.timeline.checkFutureRetirement(change, at: now) }
                catch { throw StoreFailure.stale }
            }
            return updated
        }
    }

    private static func choice(_ row: ActualShift) -> WorkspaceShift {
        let date = row.phase.start ?? row.planned?.span.start ?? row.created
        let format = Date.FormatStyle(date: .abbreviated, time: .standard,
                                      timeZone: TimeZone(identifier: row.zone) ?? .gmt)
        let title = row.planned?.title.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        let label = [title, date.formatted(format)].filter { !$0.isEmpty }.joined(separator: " · ")
        return WorkspaceShift(id: row.id, profile: row.profile, title: label)
    }

    private static func workspace(_ profile: WorkProfile, state: FoundationState, now: Date,
                                  ledger: WorkspaceLedger, launch: WorkspaceLaunch = .journal) throws -> WorkspaceSnapshot {
        let since = profile.archived ? Date.distantPast : now.addingTimeInterval(-90 * 86_400)
        let open = try ShiftDatabase.open(profile: profile.id, in: ledger.db)
        let running = open.filter { shift in
            if case let .working(start, deadline) = shift.phase { return start <= now && (deadline.map { $0 > now } ?? true) }
            return false
        }
        let recent = try Row.fetchAll(ledger.db, sql: """
            SELECT * FROM actualShift WHERE profile=? AND status='finished'
            ORDER BY finish DESC, id DESC LIMIT 128
            """, arguments: [profile.id]).map { try ShiftDatabase.unpack($0, in: ledger.db) }
        var choices = open + recent
        var included: ChecklistKey?
        let linked: UUID?
        switch launch {
        case .note(let id), .form(_, let id): linked = id
        case .run(let key):
            guard key.profile == profile.id else { throw JournalIssue.wrongProfile }
            included = key
            switch key.source {
            case .prompted(let id), .shift(let id): linked = id
            default: linked = nil
            }
        case .journal: linked = nil
        }
        if let linked, !choices.contains(where: { $0.id == linked }) {
            guard let row = try ShiftDatabase.fetch(linked, in: ledger.db), row.profile == profile.id else {
                throw JournalIssue.missingLink
            }
            choices.append(row)
        }
        return try ledger.snapshot(profile: profile, shifts: choices.map(choice),
                                   suggested: running.count == 1 ? running.first?.id : nil,
                                   since: since, including: included, published: state.revision)
    }

    func workspace(_ owner: UUID) throws -> WorkspaceSnapshot {
        try workspace(owner, launch: .journal)
    }

    func workspace(_ owner: UUID, launch: WorkspaceLaunch) throws -> WorkspaceSnapshot {
        let now = clock.now()
        return try access().read { db in
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(owner, in: state, module: .workspace, history: true)
            return try Self.workspace(profile, state: state, now: now, ledger: WorkspaceLedger(db: db), launch: launch)
        }
    }

    func journal(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) throws -> JournalQuery.Page {
        try access().read { db in
            let state = try FoundationDatabase.read(db)
            _ = try Self.owner(query.profile, in: state, module: .workspace, history: true)
            guard state.revision == generation else { throw JournalIssue.stale }
            let ledger = WorkspaceLedger(db: db)
            return try ledger.page(query, after: after, expected: ledger.generation(query.profile), published: generation)
        }
    }

    func photo(_ owner: UUID, id: UUID) throws -> Data? {
        let files = attachments
        return try access().read { db in
            _ = try Self.owner(owner, in: FoundationDatabase.read(db), module: .workspace, history: true)
            try Task.checkCancellation()
            return try WorkspaceLedger(db: db, files: files).photo(id, profile: owner)
        }
    }

    func saveWorkspace(_ change: WorkspaceChange, owner: UUID, generation: Int,
                       staged: [UUID: Data]) throws -> WorkspaceSaved {
        let now = clock.now()
        return try withAttachments { db, files in
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(owner, in: state, module: .workspace)
            guard state.revision == generation else { throw JournalIssue.stale }
            if case .checklist(let previous?, _) = change, !previous.archived {
                try ChecklistEngine(db: db, now: now).finishPublication(state, owner: owner, template: previous.id)
            }
            let ledger = WorkspaceLedger(db: db, files: files)
            let writer = WorkspaceWriter(ledger: ledger, profile: profile, now: now)
            let event = try writer.save(change, generation: ledger.generation(owner), staged: staged,
                shift: { try ShiftDatabase.fetch($0, in: db).map(Self.choice) },
                validate: WorkspaceJPEG.validate, reserve: { event, files in
                    for (id, bytes) in files {
                        try Task.checkCancellation()
                        let image = WorkspacePhoto(id: id, profile: owner, bytes: bytes)
                        try TrackingBudget.reserve(.module(.photo(image)), in: db)
                    }
                    try TrackingBudget.reserve(.module(.workspace(event)), in: db)
                })
            let updated = try Self.advance(state, in: db)
            let snapshot = try Self.workspace(profile, state: updated, now: now, ledger: ledger)
            return WorkspaceSaved(state: updated, snapshot: snapshot, added: event.value.fileIDs.intersection(staged.keys))
        }
    }
}
