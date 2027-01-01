import Foundation
import GRDB

struct WorkspaceLedger {
    let db: Database
    let files: WorkspaceFiles?

    let display: RegionalDisplay

    init(db: Database, files: WorkspaceFiles? = nil, formats: RegionalPreferences = .init()) {
        display = RegionalDisplay(formats)
        self.db = db
        self.files = files
    }

    func generation(_ profile: UUID) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(ordinal),0) FROM workspaceRevision WHERE profile=?",
                         arguments: [profile]) ?? 0
    }

    func history(profile: UUID, after number: Int, limit: Int) throws -> [WorkspaceEvent] {
        guard number >= 0, (1...256).contains(limit), number <= Int.max - limit else { throw StoreFailure.invalid }
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, payload FROM workspaceRevision
            WHERE profile=? AND ordinal>? ORDER BY ordinal LIMIT ?
            """, arguments: [profile, number, limit])
        return try rows.enumerated().map { index, row in
            try Task.checkCancellation()
            let value = try ArchiveJSON.decode(WorkspaceEvent.self, from: row.decode(forColumn: "payload"))
            guard value.profile == profile, try row.decode(forColumn: "id") == value.id,
                  value.number == number + index + 1 else { throw StoreFailure.damaged }
            return value
        }
    }

    func head(profile: UUID, kind: String, target: String) throws -> WorkspaceEvent.Revision? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT h.event, r.payload FROM workspaceHead h JOIN workspaceRevision r ON h.event=r.id
            WHERE h.profile=? AND h.kind=? AND h.target=?
            """, arguments: [profile, kind, target]) else { return nil }
        let event = try ArchiveJSON.decode(WorkspaceEvent.self, from: row.decode(forColumn: "payload"))
        guard event.profile == profile, event.value.kind == kind, event.value.key == target,
              try row.decode(forColumn: "event") == event.id else { throw StoreFailure.damaged }
        return event.value
    }

    func record(profile: UUID, id: UUID) throws -> JournalRecord? {
        guard let value = try head(profile: profile, kind: "record", target: id.uuidString) else { return nil }
        guard case let .record(record) = value else { throw StoreFailure.damaged }
        return record
    }

    /// Seek strictly past the last scanned key, even when the previous page
    /// had no hits. Retain one lookahead row for JournalQuery's continuation.
    func page(_ query: JournalQuery, after cursor: JournalQuery.Cursor?, expected: Int,
              limit: Int = 30, budget: Int = 96, published: Int? = nil) throws -> JournalQuery.Page {
        guard try generation(query.profile) == expected else { throw JournalIssue.stale }
        guard (1...256).contains(budget), (1...budget).contains(limit) else { throw JournalIssue.invalid }
        let asc = query.order == .oldest
        let order = asc ? "ASC" : "DESC"
        let compare = asc ? ">" : "<"
        let columns = "target, occurred, (SELECT length(payload) FROM workspaceRevision WHERE id=event) AS bytes"
        let scope = "FROM workspaceHead WHERE profile=? AND kind='record' AND archived=0"
        let sort = "ORDER BY occurred \(order), target \(order) LIMIT ?"
        let rows: [Row]
        if let position = cursor?.position {
            rows = try Row.fetchAll(db, sql: """
                SELECT \(columns) \(scope) AND (occurred,target) \(compare) (?,?) \(sort)
                """, arguments: [query.profile, position.occurred.timeIntervalSinceReferenceDate,
                                 position.id.uuidString, budget + 1])
        } else {
            rows = try Row.fetchAll(db, sql: "SELECT \(columns) \(scope) \(sort)",
                                    arguments: [query.profile, budget + 1])
        }
        var records = [JournalRecord]()
        var bytes = 0
        var scan = budget
        for row in rows {
            try Task.checkCancellation()
            let key: String = try row.decode(forColumn: "target")
            guard case let .record(record)? = try head(profile: query.profile, kind: "record", target: key),
                  !record.deleted, try row.decode(forColumn: "occurred") == record.draft.occurred.timeIntervalSinceReferenceDate
            else { throw StoreFailure.damaged }
            records.append(record)
            if records.count > scan { break }
            let size: Int = try row.decode(forColumn: "bytes")
            guard (1...ArchiveFrames.frameLimit).contains(size) else { throw StoreFailure.damaged }
            bytes += size
            if bytes >= 2 * 1024 * 1024 { scan = records.count }
        }
        return try query.page(from: records, generation: published ?? expected, after: cursor, limit: limit, scanLimit: scan)
    }

    /// Resolve only the run identities needed by an editor, history page or
    /// notification projection. Records are never joined into the catalog.
    enum Scope {
        case edit(WorkspaceWriter.Links)
        case page(including: ChecklistKey?)
        case reminders(shifts: Set<UUID>)
    }

    func snapshot(profile: WorkProfile, shifts: [WorkspaceShift], suggested: UUID?,
                  scope: Scope, published: Int? = nil) throws -> WorkspaceSnapshot {
        guard let zone = TimeZone(identifier: profile.zone) else { throw StoreFailure.invalid }
        var catalog = [JournalItem]()
        var forms = [FormTemplate]()
        var lists = [ChecklistTemplate]()
        var runs = [ChecklistRun]()
        var reminders = [WorkspaceReminder.Rule]()
        let rows: [Row]
        switch scope {
        case .reminders(let reminderShifts):
            // Shifting the beginning of a fact leaves its linked runs intact.
            // Include completed rows even when their creation predates the
            // corrected beginning, without loading unrelated past occurrences.
            var relevant = try Row.fetchAll(db, sql: """
                SELECT kind,target FROM workspaceHead WHERE profile=? AND kind IN ('form','checklist','reminder')
                ORDER BY kind,occurred DESC,target
                """, arguments: [profile.id])
            for shift in reminderShifts {
                try Task.checkCancellation()
                relevant += try Row.fetchAll(db, sql: """
                    SELECT kind,target FROM workspaceHead WHERE profile=? AND kind='run' AND shift=?
                    """, arguments: [profile.id, shift])
            }
            rows = relevant
        case .edit(var links):
            // Scope every lookup to the same transaction and owner. In
            // particular, never replay today's catalog against older events.
            try Task.checkCancellation()
            rows = []
            if let id = links.reminder,
               case .reminder(let prior)? = try head(profile: profile.id, kind: "reminder", target: id.uuidString) {
                reminders.append(prior)
                links.include(prior.destination)
            }
            if let run = links.run,
               case .run(let prior)? = try head(profile: profile.id, kind: "run", target: run.storageKey) {
                runs.append(prior)
            }
            for id in links.catalog {
                if case .catalog(let item)? = try head(profile: profile.id, kind: "catalog", target: id.uuidString) {
                    catalog.append(item)
                }
            }
            for id in links.forms {
                if case .form(let item)? = try head(profile: profile.id, kind: "form", target: id.uuidString) {
                    forms.append(item)
                }
            }
            for id in links.checklists {
                if case .checklist(let item)? = try head(profile: profile.id, kind: "checklist", target: id.uuidString) {
                    lists.append(item)
                }
            }
        case .page(let run):
            rows = try Row.fetchAll(db, sql: """
                SELECT kind,target FROM workspaceHead WHERE profile=? AND kind IN ('catalog','form','checklist','reminder')
                ORDER BY kind,occurred DESC,target
                """, arguments: [profile.id])
            guard let published else { throw StoreFailure.invalid }
            runs = try runPage(profile.id, generation: published, group: .all, after: nil).rows
            if let run, !runs.contains(where: { $0.id.storageKey == run.storageKey }),
               case .run(let value)? = try head(profile: profile.id, kind: "run", target: run.storageKey) {
                runs.append(value)
            }
            if let run, runs.contains(where: { $0.id.storageKey == run.storageKey && $0.id != run }) {
                throw JournalIssue.stale
            }
        }
        for row in rows {
            try Task.checkCancellation()
            guard let value = try head(profile: profile.id, kind: row.decode(forColumn: "kind"),
                                       target: row.decode(forColumn: "target")) else { throw StoreFailure.damaged }
            switch value {
            case .catalog(let item): catalog.append(item)
            case .form(let template): forms.append(template)
            case .checklist(let list): lists.append(list)
            case .run(let run): runs.append(run)
            case .reminder(let rule): reminders.append(rule)
            case .removeReminder: continue
            case .record: throw StoreFailure.damaged
            }
        }
        let versions = try profile.archived && published != nil ? schemas(profile.id) : ([], [])
        return try WorkspaceSnapshot(profile: profile.id, profileName: profile.name, zone: zone,
                                     generation: published ?? generation(profile.id), shifts: shifts, suggestedShift: suggested,
                                     catalog: catalog, forms: forms, checklists: lists, runs: runs,
                                     reminders: reminders, archived: profile.archived,
                                     formHistory: versions.0, checklistHistory: versions.1)
    }

    /// Only for archived profile inspection. Skip the journal records and
    /// repeated visibility changes that carry the same immutable schema.
    private func schemas(_ owner: UUID) throws -> ([FormVersion], [ChecklistVersion]) {
        var forms: [FormVersion] = []
        var lists: [ChecklistVersion] = []
        var seen: Set<UUID> = []
        var after = 0
        while true {
            try Task.checkCancellation()
            let rows = try Row.fetchAll(db, sql: """
                SELECT ordinal, payload FROM workspaceRevision
                WHERE profile=? AND ordinal>? AND kind IN ('form','checklist') ORDER BY ordinal LIMIT 8
                """, arguments: [owner, after])
            for row in rows {
                let entry = try ArchiveJSON.decode(WorkspaceEvent.self, from: row.decode(forColumn: "payload"))
                after = try row.decode(forColumn: "ordinal")
                guard entry.profile == owner, entry.number == after else { throw StoreFailure.damaged }
                switch entry.value {
                case .form(let form):
                    if seen.insert(form.current.id).inserted { forms.append(form.current) }
                case .checklist(let list):
                    if seen.insert(list.current.id).inserted { lists.append(list.current) }
                default: throw StoreFailure.damaged
                }
            }
            if rows.count < 8 { return (forms, lists) }
        }
    }

    func photo(_ id: UUID, profile: UUID) throws -> Data? {
        guard let row = try Row.fetchOne(db, sql: "SELECT fileID,size,digest FROM workspacePhoto WHERE profile=? AND id=?",
                                            arguments: [profile, id]) else { return nil }
        guard let files else { throw StoreFailure.invalid }
        return try files.read(row.decode(forColumn: "fileID"), bytes: row.decode(forColumn: "size"),
                              digest: row.decode(forColumn: "digest"))
    }

    func addPhoto(_ id: UUID, profile: UUID, jpeg: Data, validate: (Data) throws -> Void) throws {
        guard !jpeg.isEmpty, jpeg.count <= 4 * 1024 * 1024 else { throw StoreFailure.invalid }
        try validate(jpeg)
        guard let files else { throw StoreFailure.invalid }
        let record = try files.stage(jpeg)
        try db.execute(sql: "INSERT INTO workspacePhoto(id,profile,fileID,size,digest) VALUES(?,?,?,?,?)",
                       arguments: [id, profile, record.key, jpeg.count, record.digest])
    }

    /// The transaction comes from current database heads, with the relevant
    /// shift handles and the verified photos of this profile. Never accept a
    /// presentation snapshot from a client as the authority for a write.
    func insert(_ row: WorkspaceEvent, checkedBy transaction: WorkspaceTransaction) throws {
        let profile = row.profile
        let previous = try generation(profile)
        guard previous == transaction.snapshot.generation else { throw StoreFailure.stale }
        try transaction.verify(row)
        let kind = row.value.kind
        let key = row.value.key
        let prior = try head(profile: profile, kind: kind, target: key)
        var pinned: UUID?
        var object: String?
        var category: String?
        var template: String?
        var date = row.recorded
        var inactive = false
        let shift = row.value.shiftID
        switch row.value {
        case .record(let value):
            guard transaction.head.map(WorkspaceEvent.Revision.record) == prior else { throw StoreFailure.stale }
            date = value.draft.occurred
            inactive = value.deleted
            category = value.draft.category?.id.uuidString
            object = value.draft.object?.reference?.id.uuidString
            template = value.draft.form?.version.templateID.uuidString
            if transaction.head?.draft.form == nil { pinned = value.draft.form?.id }
        case .catalog(let item):
            guard transaction.snapshot.catalog.first(where: { $0.id == item.id }).map(WorkspaceEvent.Revision.catalog) == prior
            else { throw StoreFailure.stale }
            inactive = item.archived
        case .form(let form):
            let original = transaction.snapshot.forms.first { $0.id == form.id }
            guard original.map(WorkspaceEvent.Revision.form) == prior else { throw StoreFailure.stale }
            if original?.current.id != form.current.id { pinned = form.current.id }
            inactive = form.archived
        case .checklist(let list):
            let original = transaction.snapshot.checklists.first { $0.id == list.id }
            guard original.map(WorkspaceEvent.Revision.checklist) == prior else { throw StoreFailure.stale }
            if original?.current.id != list.current.id { pinned = list.current.id }
            inactive = list.archived
        case .run(let run):
            let original = transaction.snapshot.runs.first { $0.id == run.id }
            guard original.map(WorkspaceEvent.Revision.run) == prior else { throw StoreFailure.stale }
            if prior == nil, case .manual(let operation) = run.source { pinned = operation }
            date = run.created
            inactive = run.completed
            template = run.version.template.uuidString
        case .reminder(let rule):
            guard transaction.snapshot.reminders.first(where: { $0.id == rule.id }).map(WorkspaceEvent.Revision.reminder) == prior
            else { throw StoreFailure.stale }
        case .removeReminder(let id):
            guard transaction.snapshot.reminders.first(where: { $0.id == id }).map(WorkspaceEvent.Revision.reminder) == prior
            else { throw StoreFailure.stale }
            inactive = true
        }
        let data = try ModuleSchema.payload(row)
        try db.execute(sql: """
            INSERT INTO workspaceRevision(id,profile,ordinal,recorded,kind,target,payload) VALUES(?,?,?,?,?,?,?)
            """, arguments: [row.id, profile, row.number, row.recorded.timeIntervalSinceReferenceDate, kind, key, data])
        try db.execute(sql: """
            INSERT INTO workspaceHead(profile,kind,target,event,occurred,archived,objectID,category,template,shift)
            VALUES(?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(profile,kind,target) DO UPDATE SET
                event=excluded.event,occurred=excluded.occurred,archived=excluded.archived,
                objectID=excluded.objectID,category=excluded.category,template=excluded.template,shift=excluded.shift
            """, arguments: [profile, kind, key, row.id, date.timeIntervalSinceReferenceDate, inactive,
                             object, category, template, shift])
        if let pinned {
            try db.execute(sql: "INSERT INTO workspaceIdentity(id,profile,kind,target) VALUES(?,?,?,?)",
                           arguments: [pinned, profile, kind, key])
        }
        for id in row.value.fileIDs {
            try db.execute(sql: "INSERT INTO workspacePhotoLink(profile,event,photo) VALUES(?,?,?)",
                           arguments: [profile, row.id, id])
        }
    }
}
