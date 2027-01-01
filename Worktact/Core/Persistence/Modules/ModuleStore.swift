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
            let book = try PayLedger(db: db).statement(profile, request: request, now: now)
            return try PayPage(profile: profile, book: book, workRevision: Int64(state.revision),
                               request: request, now: now, archiveGaps: state.archiveGaps?[owner] ?? []) { period in
                let reader = TrackingWriter(state: state, now: now, in: db, includingArchived: true)
                let page = try reader.page(for: [owner], range: period.range)
                let versions = Set(page.shifts.compactMap { $0.planned?.typeVersion })
                var types = [UUID: UUID]()
                // Only historical versions actually present on this page. A
                // later rename must not split the same type into two totals.
                for version in versions {
                    try Task.checkCancellation()
                    types[version] = try UUID.fetchOne(db, sql: """
                        SELECT typeID FROM shiftTypeVersion WHERE version=? AND profile=?
                        """, arguments: [version, owner])
                }
                return try page.earnings(profile: owner, coverage: period.coverage, types: types)
            }
        }
    }

    func payOperations(_ revision: PayRevision, bucket: PayBucket, before: Int?) throws -> PayOperations {
        try access().read { db in
            let state = try FoundationDatabase.read(db)
            let owner = try Self.owner(revision.profile, in: state, module: .earnings, history: true)
            guard revision.profileRevision == owner.revision, Int64(state.revision) == revision.workRevision else {
                throw StoreFailure.stale
            }
            return try PayLedger(db: db).operations(revision, bucket: bucket, before: before)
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
            let prior = try ledger.forWrite(event)
            guard prior.latest == expected.lastEvent else { throw StoreFailure.stale }
            let baseline: PayBook?
            if expected.factorReview != nil {
                guard case let .factors(_, bucket, _) = event.entry else { throw StoreFailure.stale }
                let request = PayRequest(calendar: bucket.calendar, day: bucket.first, currency: bucket.currency.code)
                baseline = try ledger.statement(profile, request: request, now: workClock.now())
            } else { baseline = nil }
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
            let target: PayBucket?
            switch event.entry {
            case .factors(_, let bucket, _), .adjustment(_, _, let bucket): target = bucket
            default: target = nil
            }
            if inserted, let bucket = target {
                // Time can cross a premium boundary without changing the
                // database revision. Reprice inside the rollback boundary.
                let period = try saved.period(for: bucket)
                let reader = TrackingWriter(state: state, now: now, in: db)
                let page = try reader.page(for: [profile.id], range: period.range)
                var (source, _) = try page.earnings(profile: profile.id, coverage: period.coverage)
                try source.applyAvailability(archived: false, gaps: state.archiveGaps?[profile.id] ?? [])
                let selected = PayRequest(calendar: bucket.calendar, day: bucket.first, currency: bucket.currency.code)
                let statement = try ledger.statement(profile, request: selected, now: now)
                let checked = try PayProjection(book: statement, bucket: bucket, source: source,
                                                asOf: now, diagnoseOverlaps: true)
                switch event.entry {
                case .adjustment(let posting, _, _):
                    guard statement.adjustments.contains(posting) else { throw StoreFailure.damaged }
                    try checked.actual.settlement.checkNewAdjustment(posting)
                case .factors(let inputs, _, _):
                    try checked.checkInputs(for: inputs.version)
                    if let consent = expected.factorReview, let baseline {
                        let before = try PayProjection(book: baseline, bucket: bucket, source: source,
                                                       asOf: now, diagnoseOverlaps: true)
                        try consent.verify(event: event, before: before, after: checked, at: now, work: source)
                    }
                default: throw StoreFailure.stale
                }
            }
            if inserted, case .change(let change) = event.entry {
                do { try prior.timeline.checkFutureRetirement(change, at: now) }
                catch { throw StoreFailure.stale }
            }
            return updated
        }
    }

    private static func workspace(_ profile: WorkProfile, state: FoundationState, now: Date,
                                  ledger: WorkspaceLedger, launch: WorkspaceLaunch = .journal) throws -> WorkspaceSnapshot {
        let running = try UUID.fetchAll(ledger.db, sql: """
            SELECT id FROM actualShift
            WHERE profile=? AND status='working' AND begin<=? AND (deadline IS NULL OR deadline>?)
            ORDER BY begin,id LIMIT 2
            """, arguments: [profile.id, now.timeIntervalSinceReferenceDate, now.timeIntervalSinceReferenceDate])
        let suggested = running.count == 1 ? running.first : nil
        var choices = try ledger.shiftPage(profile.id, generation: state.revision, after: nil).rows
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
        for id in [suggested, linked].compactMap({ $0 }) where !choices.contains(where: { $0.id == id }) {
            choices.append(try ledger.choice(profile.id, id: id))
        }
        return try ledger.snapshot(profile: profile, shifts: choices, suggested: suggested,
                                   scope: .page(including: included), published: state.revision)
    }

    func workspace(_ owner: UUID) throws -> WorkspaceSnapshot {
        try workspace(owner, launch: .journal)
    }

    func workspace(_ owner: UUID, launch: WorkspaceLaunch) throws -> WorkspaceSnapshot {
        let now = clock.now()
        return try access().read { db in
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(owner, in: state, module: .workspace, history: true)
            return try Self.workspace(profile, state: state, now: now, ledger: WorkspaceLedger(db: db, formats: state.preferences.formats),
                                      launch: launch)
        }
    }

    func journal(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) throws -> JournalQuery.Page {
        try access().read { db in
            let state = try FoundationDatabase.read(db)
            _ = try Self.owner(query.profile, in: state, module: .workspace, history: true)
            guard state.revision == generation else { throw JournalIssue.stale }
            if case .linked(let id) = query.shift {
                guard try Int.fetchOne(db, sql: "SELECT 1 FROM actualShift WHERE profile=? AND id=?",
                                       arguments: [query.profile, id]) == 1 else { throw JournalIssue.missingLink }
            }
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
            let ledger = WorkspaceLedger(db: db, files: files, formats: state.preferences.formats)
            let writer = WorkspaceWriter(ledger: ledger, profile: profile, now: now)
            let event = try writer.save(change, generation: ledger.generation(owner), staged: staged,
                shift: { try ledger.choice(owner, id: $0) },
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

extension LocalRepository: WorkspaceDraftReading {
    /// Read the record head and any historical picker choice at the same
    /// generation. A subsequent write still checks this generation atomically.
    func reviewDraft(_ owner: UUID, launch: WorkspaceLaunch, record: UUID?) throws -> WorkspaceDraftReview {
        let now = clock.now()
        return try access().read { db in
            try Task.checkCancellation()
            let state = try FoundationDatabase.read(db)
            let profile = try Self.owner(owner, in: state, module: .workspace, history: true)
            let ledger = WorkspaceLedger(db: db, formats: state.preferences.formats)
            let snapshot = try Self.workspace(profile, state: state, now: now, ledger: ledger, launch: launch)
            let head = try record.flatMap { try ledger.record(profile: owner, id: $0) }
            return WorkspaceDraftReview(snapshot: snapshot, head: head)
        }
    }
}
