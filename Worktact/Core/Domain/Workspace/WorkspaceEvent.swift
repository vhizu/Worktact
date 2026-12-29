import Foundation

/// An immutable revision stores the resulting value, never an executable
/// command. Import re-derives the same transition against the previous head.
struct WorkspaceEvent: Codable, Sendable, Equatable, Identifiable {
    enum Revision: Codable, Sendable, Equatable {
        case record(JournalRecord)
        case catalog(JournalItem)
        case form(FormTemplate)
        case checklist(ChecklistTemplate)
        case run(ChecklistRun)
        case reminder(WorkspaceReminder.Rule)
        case removeReminder(UUID)

        var kind: String {
            switch self {
            case .record: "record"
            case .catalog: "catalog"
            case .form: "form"
            case .checklist: "checklist"
            case .run: "run"
            case .reminder, .removeReminder: "reminder"
            }
        }

        var key: String {
            switch self {
            case .record(let value): value.id.uuidString
            case .catalog(let value): value.id.uuidString
            case .form(let value): value.id.uuidString
            case .checklist(let value): value.id.uuidString
            case .run(let value): value.id.storageKey
            case .reminder(let value): value.id.uuidString
            case .removeReminder(let id): id.uuidString
            }
        }

        var fileIDs: Set<UUID> {
            switch self {
            case .record(let record):
                record.draft.attachmentIDs.union(record.draft.form?.version.defaultPhotoIDs ?? [])
            case .form(let template): template.current.defaultPhotoIDs
            case .catalog(let item): Set(item.detail.files)
            default: []
            }
        }

        var shiftID: UUID? {
            switch self {
            case .record(let record): record.draft.shift
            case .run(let run):
                switch run.source {
                case .shift(let id), .prompted(let id): id
                default: nil
                }
            default: nil
            }
        }
    }

    let id: UUID
    let profile: UUID
    let number: Int
    let recorded: Date
    let value: Revision

    // Optional for backward compatibility. Only a transfer can set this.
    // Replaying it requires the same prior head and the same published target.
    struct Migration: Codable, Sendable, Equatable {
        let from: UUID
        let to: UUID
    }
    let migration: Migration?

    init(id: UUID, profile: UUID, number: Int, recorded: Date, value: Revision, migration: Migration? = nil) {
        self.id = id
        self.profile = profile
        self.number = number
        self.recorded = recorded
        self.value = value
        self.migration = migration
    }
}

extension FormVersion {
    /// Defaults belong to the immutable schema even when the answer is
    /// omitted or was explicitly cleared. Do not count them as answers.
    var defaultPhotoIDs: Set<UUID> {
        schema.defaultPhotoIDs
    }
}

extension FormDraft {
    var defaultPhotoIDs: Set<UUID> {
        Set(fields.compactMap {
            if case .photo(let id) = $0.initial { return id }
            return nil
        })
    }
}

extension ChecklistKey {
    var storageKey: String {
        let prefix = template.uuidString + "/"
        switch source {
        case .manual(let id): return prefix + "manual/" + id.uuidString
        // An explicit start and an automatic start compete for the same occurrence.
        case .shift(let id), .prompted(let id): return prefix + "shift/" + id.uuidString
        case let .scheduled(slot, day):
            return prefix + "scheduled/" + slot.uuidString + "/\(day.year)-\(day.month)-\(day.day)"
        }
    }
}

/// Inputs are scoped by a single database transaction. Look up the actual
/// record by ID, including a tombstone. Files must be verified for this owner.
struct WorkspaceTransaction: Sendable {
    let snapshot: WorkspaceSnapshot
    let head: JournalRecord?
    let shifts: Set<UUID>
    let files: Set<UUID>

    private var links: JournalContext {
        JournalContext(profile: snapshot.profile,
            catalog: Dictionary(uniqueKeysWithValues: snapshot.catalog.map { ($0.id, $0) }),
            shifts: shifts, files: files,
            templates: Dictionary(uniqueKeysWithValues: snapshot.forms.map { ($0.id, $0) }))
    }

    func prepare(_ change: WorkspaceChange, at now: Date, id: UUID = UUID()) throws -> WorkspaceEvent {
        try change.validate(in: snapshot)
        let value: WorkspaceEvent.Revision
        switch change {
        case let .record(key, previous, draft):
            guard previous == head else { throw JournalIssue.stale }
            if let previous {
                let updated = try previous.applying(.edit(draft), expected: previous.revision, confirmed: true,
                                                    now: now, in: links)
                guard updated != previous else { throw JournalIssue.invalid }
                value = .record(updated)
            } else {
                value = .record(try JournalRecord(id: key, draft: draft, now: now, in: links))
            }
        case .migrate(let previous, let confirmedVersion, let entry):
            guard previous == head, let old = previous.draft.form else { throw JournalIssue.stale }
            let updated = try previous.applying(.migrate(confirmedVersion: confirmedVersion, entry: entry),
                                                expected: previous.revision, confirmed: true, now: now, in: links)
            return try event(.record(updated), at: now, id: id,
                             migration: .init(from: old.version.id, to: confirmedVersion))
        case .delete(let previous):
            guard previous == head else { throw JournalIssue.stale }
            value = .record(try previous.applying(.delete, expected: previous.revision, confirmed: true,
                                                   now: now, in: links))
        case .catalog(let previous, let item):
            guard previous != item else { throw JournalIssue.invalid }
            try links.check(item)
            value = .catalog(item)
        case .form(_, let template):
            value = .form(template)
        case .checklist(_, let checklist):
            value = .checklist(checklist)
        case .run(let previous, let run):
            try check(run, after: previous, now: now)
            value = .run(run)
        case .reminder(let previous, let reminder):
            if let reminder { value = .reminder(reminder) }
            else if let previous { value = .removeReminder(previous.id) }
            else { throw JournalIssue.invalid }
        }
        return try event(value, at: now, id: id)
    }

    private func event(_ value: WorkspaceEvent.Revision, at now: Date, id: UUID,
                       migration: WorkspaceEvent.Migration? = nil) throws -> WorkspaceEvent {
        guard snapshot.generation < Int.max, WorkCalendar(timeZone: .gmt).localDay(containing: now) != nil
        else { throw JournalIssue.invalid }
        if let shift = value.shiftID, !shifts.contains(shift) { throw JournalIssue.missingLink }
        guard files.isSuperset(of: value.fileIDs) else { throw JournalIssue.missingLink }
        return WorkspaceEvent(id: id, profile: snapshot.profile, number: snapshot.generation + 1,
                              recorded: now, value: value, migration: migration)
    }

    private func check(_ run: ChecklistRun, after prior: ChecklistRun?, now: Date) throws {
        guard run.modified <= now else { throw ChecklistIssue.malformed }
        let before = prior?.checked ?? []
        let delta = run.checked.symmetricDifference(before).count
        let steps = run.revision - (prior?.revision ?? 0)
        let wasClosed = prior?.completed ?? false
        let reopen = wasClosed && (delta > 0 || !run.completed)
        let finish = run.completed && (delta > 0 || !wasClosed)
        let minimum = delta + (reopen ? 1 : 0) + (finish ? 1 : 0)
        guard steps >= minimum, (steps - minimum).isMultiple(of: 2) else { throw ChecklistIssue.stale }
    }

    func automatic(_ key: ChecklistKey, at now: Date, id: UUID = UUID()) throws -> WorkspaceEvent? {
        guard key.source.isAutomaticallyCreated else { throw ChecklistIssue.wrongTarget }
        guard let template = snapshot.checklists.first(where: { $0.id == key.template }),
              key.profile == snapshot.profile else { throw ChecklistIssue.wrongTarget }
        guard !snapshot.runs.contains(where: { $0.id.storageKey == key.storageKey }) else { return nil }
        let run = try template.start(key, at: now, basedOn: template.current.id, existing: nil)
        return try event(.run(run), at: now, id: id)
    }

    func verify(_ saved: WorkspaceEvent) throws {
        guard saved.profile == snapshot.profile else { throw JournalIssue.wrongProfile }
        let change: WorkspaceChange
        switch saved.value {
        case .record(let row):
            if let confirmation = saved.migration {
                guard let head, let entry = row.draft.form, head.draft.form?.version.id == confirmation.from,
                      entry.version.id == confirmation.to, !row.deleted else { throw JournalIssue.stale }
                change = .migrate(previous: head, confirmedVersion: confirmation.to, entry: entry)
            } else if row.deleted {
                guard let head else { throw JournalIssue.stale }
                change = .delete(head)
            } else {
                change = .record(id: row.id, previous: head, draft: row.draft)
            }
        case .catalog(let item):
            change = .catalog(previous: snapshot.catalog.first { $0.id == item.id }, value: item)
        case .form(let template):
            change = .form(previous: snapshot.forms.first { $0.id == template.id }, value: template)
        case .checklist(let list):
            change = .checklist(previous: snapshot.checklists.first { $0.id == list.id }, value: list)
        case .run(let run):
            let prior = snapshot.runs.first { $0.id.storageKey == run.id.storageKey }
            if let prior, prior.id != run.id { throw ChecklistIssue.stale }
            if prior == nil, run.source.isAutomaticallyCreated {
                guard try automatic(run.id, at: saved.recorded, id: saved.id) == saved else { throw ChecklistIssue.stale }
                return
            }
            change = .run(previous: prior, value: run)
        case .reminder(let rule):
            change = .reminder(previous: snapshot.reminders.first { $0.id == rule.id }, value: rule)
        case .removeReminder(let id):
            change = .reminder(previous: snapshot.reminders.first { $0.id == id }, value: nil)
        }
        guard try prepare(change, at: saved.recorded, id: saved.id) == saved else { throw JournalIssue.stale }
    }
}
