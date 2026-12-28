import Foundation
import GRDB

/// Read-only replay. Keep editable catalog heads for the current profile.
/// Seek a record's or run's preceding revision from the already checked
/// SQL prefix, so long journal histories are never accumulated in memory.
struct ModuleWorkspaceAudit {
    private let db: Database
    private let profile: WorkProfile
    private var catalog = [UUID: JournalItem]()
    private var forms = [UUID: FormTemplate]()
    private var checklists = [UUID: ChecklistTemplate]()
    private var reminders = [UUID: WorkspaceReminder.Rule]()
    private var published = Set<UUID>()

    init(db: Database, profile: WorkProfile) {
        self.db = db
        self.profile = profile
    }

    private func previous(_ event: WorkspaceEvent) throws -> WorkspaceEvent.Revision? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT payload FROM workspaceRevision
            WHERE profile=? AND kind=? AND target=? AND ordinal<? ORDER BY ordinal DESC LIMIT 1
            """, arguments: [profile.id, event.value.kind, event.value.key, event.number]) else { return nil }
        return try ArchiveJSON.decode(WorkspaceEvent.self, from: row.decode(forColumn: "payload")).value
    }

    mutating func verify(_ event: WorkspaceEvent, shift: (UUID) throws -> WorkspaceShift?) throws
      -> (head: Bool, identity: Bool) {
        guard let zone = TimeZone(identifier: profile.zone) else { throw StoreFailure.damaged }
        var shifts = [WorkspaceShift]()
        if let key = event.value.shiftID {
            guard let item = try shift(key), item.id == key, item.profile == profile.id else {
                throw JournalIssue.missingLink
            }
            shifts.append(item)
        }
        var record: JournalRecord?
        var priorRun: ChecklistRun?
        switch event.value {
        case .record:
            if case .record(let old)? = try previous(event) { record = old }
        case .run:
            if case .run(let old)? = try previous(event) { priorRun = old }
        case .reminder(let rule):
            // A removal leaves a tombstone in workspaceHead. As in the
            // writer, a later creation needs its own independent identity.
            if reminders[rule.id] == nil, try previous(event) != nil { throw StoreFailure.damaged }
        default: break
        }
        // Audit the same source edges against the checked revision prefix.
        // Never use workspaceHead to decide which version was current here.
        var links = WorkspaceWriter.Links(event.value)
        if let record { links.include(record.draft) }
        let priorRule = links.reminder.flatMap { reminders[$0] }
        if let priorRule { links.include(priorRule.destination) }
        let snapshot = try WorkspaceSnapshot(profile: profile.id, profileName: profile.name, zone: zone,
            generation: event.number - 1, shifts: shifts, catalog: links.catalog.compactMap { catalog[$0] },
            forms: links.forms.compactMap { forms[$0] }, checklists: links.checklists.compactMap { checklists[$0] },
            runs: [priorRun].compactMap { $0 }, reminders: [priorRule].compactMap { $0 })
        let tx = WorkspaceTransaction(snapshot: snapshot, head: record, shifts: Set(shifts.map(\.id)),
                                      files: event.value.fileIDs)
        try tx.verify(event)

        var pinned: UUID?
        var object: String?
        var category: String?
        var template: String?
        var occurred = event.recorded
        var archived = false
        switch event.value {
        case .record(let row):
            if record?.draft.form == nil { pinned = row.draft.form?.id }
            occurred = row.draft.occurred
            object = row.draft.object?.reference?.id.uuidString
            category = row.draft.category?.id.uuidString
            template = row.draft.form?.version.templateID.uuidString
            archived = row.deleted
        case .run(let row):
            if priorRun == nil, case .manual(let id) = row.source { pinned = id }
            occurred = row.created
            template = row.version.template.uuidString
            archived = row.completed
        case .catalog(let row):
            catalog[row.id] = row
            archived = row.archived
        case .form(let row):
            if forms[row.id]?.current.id != row.current.id { pinned = row.current.id }
            forms[row.id] = row
            archived = row.archived
        case .checklist(let row):
            if checklists[row.id]?.current.id != row.current.id { pinned = row.current.id }
            checklists[row.id] = row
            archived = row.archived
        case .reminder(let row):
            reminders[row.id] = row
        case .removeReminder(let id):
            reminders[id] = nil
            archived = true
        }
        let kind = event.value.kind
        let key = event.value.key
        if let pinned {
            // Several historical versions of one template share a target.
            // Each must have its own immutable version ID.
            if kind == "form" || kind == "checklist" {
                guard published.insert(pinned).inserted else { throw StoreFailure.damaged }
            }
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM workspaceIdentity WHERE id=? AND profile=? AND kind=? AND target=?
                """, arguments: [pinned, profile.id, kind, key]) == 1 else { throw StoreFailure.damaged }
        }
        let successor = try Int.fetchOne(db, sql: """
            SELECT 1 FROM workspaceRevision WHERE profile=? AND kind=? AND target=? AND ordinal>? LIMIT 1
            """, arguments: [profile.id, kind, key, event.number])
        if successor == nil {
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM workspaceHead WHERE profile=? AND kind=? AND target=? AND event=?
                  AND occurred=? AND archived=? AND objectID IS ? AND category IS ? AND template IS ? AND shift IS ?
                """, arguments: [profile.id, kind, key, event.id, occurred.timeIntervalSinceReferenceDate,
                                 archived, object, category, template, event.value.shiftID]) == 1 else {
                throw StoreFailure.damaged
            }
        }
        return (successor == nil, pinned != nil)
    }
}
