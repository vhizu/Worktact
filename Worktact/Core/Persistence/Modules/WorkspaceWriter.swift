import Foundation
import GRDB

/// This layer never accepts an editor snapshot as proof of ownership.
/// The caller supplies the persisted profile and a lookup into the same
/// database transaction, including for historical (no longer visible) shifts.
struct WorkspaceWriter {
    let ledger: WorkspaceLedger
    let profile: WorkProfile
    let now: Date

    struct Links {
        var record: UUID?
        var shift: UUID?
        var run: ChecklistKey?
        var files = Set<UUID>()
        var catalog = Set<UUID>()
        var forms = Set<UUID>()
        var checklists = Set<UUID>()
        var reminder: UUID?

        /// Include the persisted edge as well as its replacement. A frozen
        /// reference may point to a renamed or archived catalog entry.
        mutating func include(_ draft: JournalDraft) {
            if let id = draft.object?.reference?.id { catalog.insert(id) }
            if let id = draft.category?.id { catalog.insert(id) }
            if let id = draft.form?.version.templateID { forms.insert(id) }
        }

        mutating func include(_ destination: WorkspaceReminder.Destination) {
            switch destination {
            case .form(let id): forms.insert(id)
            case .checklist(let id): checklists.insert(id)
            }
        }

        init(_ change: WorkspaceChange) {
            switch change {
            case .record(let id, _, let draft):
                record = id
                shift = draft.shift
                files = draft.attachmentIDs.union(draft.form?.version.defaultPhotoIDs ?? [])
                include(draft)
            case .migrate(let previous, _, let entry):
                var updated = previous.draft
                updated.form = entry
                self = Links(.record(id: previous.id, previous: previous, draft: updated))
            case .delete(let previous): self = Links(WorkspaceEvent.Revision.record(previous))
            case .catalog(_, let item): self = Links(WorkspaceEvent.Revision.catalog(item))
            case .form(_, let template): self = Links(WorkspaceEvent.Revision.form(template))
            case .run(_, let run): self = Links(WorkspaceEvent.Revision.run(run))
            case .checklist(_, let list): self = Links(WorkspaceEvent.Revision.checklist(list))
            case .reminder(let previous, let rule):
                reminder = rule?.id ?? previous?.id
                if let rule { include(rule.destination) }
            }
        }

        init(_ revision: WorkspaceEvent.Revision) {
            files = revision.fileIDs
            shift = revision.shiftID
            switch revision {
            case .record(let row):
                record = row.id
                include(row.draft)
            case .catalog(let item): catalog.insert(item.id)
            case .form(let template): forms.insert(template.id)
            case .checklist(let list): checklists.insert(list.id)
            case .run(let row):
                run = row.id
                checklists.insert(row.id.template)
            case .reminder(let rule):
                reminder = rule.id
                include(rule.destination)
            case .removeReminder(let id): reminder = id
            }
        }
    }

    /// Reserve space for the event and its *new* photos before committing
    /// the transaction. Unreferenced draft photos are never written.
    func save(_ change: WorkspaceChange, generation: Int, staged: [UUID: Data],
              shift: (UUID) throws -> WorkspaceShift?, validate: (Data) throws -> Void,
              reserve: (WorkspaceEvent, [UUID: Data]) throws -> Void) throws -> WorkspaceEvent {
        guard !profile.archived else { throw JournalIssue.archived }
        guard try ledger.generation(profile.id) == generation else { throw JournalIssue.stale }
        let links = Links(change)
        let referenced = staged.filter { links.files.contains($0.key) }
        let tx = try transaction(links, staged: Set(referenced.keys), shift: shift)
        let event = try tx.prepare(change, at: now)
        guard event.value.fileIDs == links.files else { throw JournalIssue.missingLink }
        let previous: Set<UUID>
        switch change {
        case .record(_, let row?, _), .migrate(let row, _, _), .delete(let row):
            previous = WorkspaceEvent.Revision.record(row).fileIDs
        case .form(let form?, _): previous = form.current.defaultPhotoIDs
        case .catalog(let item?, _): previous = Set(item.detail.files)
        default: previous = []
        }
        for id in links.files.subtracting(previous).subtracting(referenced.keys) {
            try Task.checkCancellation()
            guard let bytes = try ledger.photo(id, profile: profile.id) else { throw JournalIssue.missingLink }
            try validate(bytes)
        }
        for (id, bytes) in referenced {
            try Task.checkCancellation()
            try ledger.addPhoto(id, profile: profile.id, jpeg: bytes, validate: validate)
        }
        try reserve(event, referenced)
        try ledger.insert(event, checkedBy: tx)
        return event
    }

    func replay(_ event: WorkspaceEvent, shift: (UUID) throws -> WorkspaceShift?) throws {
        guard event.profile == profile.id else { throw JournalIssue.wrongProfile }
        // The restored profile describes the end of the archive. Its later
        // deactivation must not invalidate an earlier transfer. Only the
        // ephemeral validator sees this copy, never the store or a live save.
        var historical = profile
        historical.archived = false
        let replay = WorkspaceWriter(ledger: ledger, profile: historical, now: now)
        let tx = try replay.transaction(Links(event.value), staged: [], shift: shift)
        try ledger.insert(event, checkedBy: tx)
    }

    func start(_ key: ChecklistKey, shift: (UUID) throws -> WorkspaceShift?,
               reserve: (WorkspaceEvent) throws -> Void) throws -> WorkspaceEvent? {
        guard !profile.archived, profile.id == key.profile else { throw JournalIssue.wrongProfile }
        guard key.source.isAutomaticallyCreated else { throw ChecklistIssue.wrongTarget }
        var choices = [WorkspaceShift]()
        if case .shift(let id) = key.source {
            guard let row = try shift(id), row.id == id, row.profile == profile.id else {
                throw JournalIssue.missingLink
            }
            choices.append(row)
        }
        if try ledger.head(profile: profile.id, kind: "run", target: key.storageKey) != nil { return nil }
        guard let zone = TimeZone(identifier: profile.zone),
              case .checklist(let template)? = try ledger.head(profile: profile.id, kind: "checklist",
                                                              target: key.template.uuidString)
        else { throw ChecklistIssue.wrongTarget }
        let snapshot = try WorkspaceSnapshot(profile: profile.id, profileName: profile.name, zone: zone,
            generation: ledger.generation(profile.id), shifts: choices, checklists: [template])
        let tx = WorkspaceTransaction(snapshot: snapshot, head: nil, shifts: Set(choices.map(\.id)), files: [])
        guard let event = try tx.automatic(key, at: now) else { return nil }
        try reserve(event)
        try ledger.insert(event, checkedBy: tx)
        return event
    }

    private func transaction(_ links: Links, staged: Set<UUID>,
                             shift: (UUID) throws -> WorkspaceShift?) throws -> WorkspaceTransaction {
        let head = try links.record.flatMap { try ledger.record(profile: profile.id, id: $0) }
        var shifts: [WorkspaceShift] = []
        if let id = links.shift {
            guard let row = try shift(id), row.id == id, row.profile == profile.id else {
                throw JournalIssue.missingLink
            }
            shifts.append(row)
        }
        for id in links.files.subtracting(staged) {
            guard try Int.fetchOne(ledger.db, sql: "SELECT 1 FROM workspacePhoto WHERE id=? AND profile=?",
                                   arguments: [id, profile.id]) == 1 else { throw JournalIssue.missingLink }
        }
        var required = links
        if let head { required.include(head.draft) }
        let snapshot = try ledger.snapshot(profile: profile, shifts: shifts, suggested: nil,
                                           scope: .edit(required))
        return WorkspaceTransaction(snapshot: snapshot, head: head, shifts: Set(shifts.map(\.id)), files: links.files)
    }
}
