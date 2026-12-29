import Foundation

struct JournalDraft: Codable, Equatable, Sendable {
    enum ObjectChoice: Codable, Equatable, Sendable {
        case free(String)
        case selected(JournalReference)

        var reference: JournalReference? {
            if case .selected(let row) = self { return row }
            return nil
        }

        var title: String {
            switch self {
            case .free(let text): text
            case .selected(let row): row.title
            }
        }
    }

    var occurred: Date
    var zone: String
    var shift: UUID?
    var category: JournalReference?
    var object: ObjectChoice?
    var title = ""
    var text = ""
    var downtime: WorkInterval?
    var files: [UUID] = []
    var form: FormEntry?

    var attachmentIDs: Set<UUID> {
        var ids = Set(files)
        for answer in form?.answers ?? [] {
            if case .photo(let file) = answer.value { ids.insert(file) }
        }
        return ids
    }

    mutating func setDowntime(start: Date, seconds: TimeInterval) throws {
        guard seconds.isFinite, let span = WorkInterval(start: start, end: start.addingTimeInterval(seconds)),
              TimeZone.supportsWorkIdentifier(zone),
              let tz = TimeZone(identifier: zone) else { throw JournalIssue.invalid }
        try Self.check(span, in: WorkCalendar(timeZone: tz))
        downtime = span
    }

    private static func check(_ span: WorkInterval, in clock: WorkCalendar) throws {
        guard clock.localDay(containing: span.start) != nil, clock.localDay(containing: span.end) != nil
        else { throw JournalIssue.invalid }
    }

    var hasEntryContent: Bool {
        !title.isEmpty || text.components(separatedBy: .newlines).contains(where: { $0.isFormLabel })
            || !files.isEmpty || downtime != nil || form != nil
    }

    func validate(profile: UUID) throws {
        guard TimeZone.supportsWorkIdentifier(zone), let tz = TimeZone(identifier: zone),
              WorkCalendar(timeZone: tz).localDay(containing: occurred) != nil,
              title.isEmpty || title.isFormLabel, !text.utf8.contains(0),
              Set(files).count == files.count, hasEntryContent else { throw JournalIssue.invalid }
        try category?.validate(.category, owner: profile)
        if let object {
            guard object.title.isFormLabel else { throw JournalIssue.invalid }
            try object.reference?.validate(.object, owner: profile)
        }
        if let downtime { try Self.check(downtime, in: WorkCalendar(timeZone: tz)) }
        if let form, form.version.profileID != profile { throw JournalIssue.wrongProfile }
    }
}

/// Each mutation yields a new immutable revision. Keep previous revisions and
/// their links in the same transaction as the optimistic head update.
struct JournalRecord: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let profile: UUID
    let revision: Int
    let created: Date
    let modified: Date
    let deleted: Bool
    let draft: JournalDraft

    init(id: UUID, draft: JournalDraft, now: Date, in context: JournalContext) throws {
        try context.check(draft, prior: nil)
        try self.init(id: id, profile: context.profile, revision: 1, created: now, modified: now,
                      deleted: false, draft: draft)
    }

    private init(id: UUID, profile: UUID, revision: Int, created: Date, modified: Date,
                 deleted: Bool, draft: JournalDraft) throws {
        let clock = WorkCalendar(timeZone: .gmt)
        guard revision > 0, created <= modified,
              clock.localDay(containing: created) != nil, clock.localDay(containing: modified) != nil,
              revision > 1 || (created == modified && !deleted) else { throw JournalIssue.invalid }
        try draft.validate(profile: profile)
        self.id = id
        self.profile = profile
        self.revision = revision
        self.created = created
        self.modified = modified
        self.deleted = deleted
        self.draft = draft
    }

    enum Change: Sendable {
        case edit(JournalDraft)
        case migrate(confirmedVersion: UUID, entry: FormEntry)
        case delete
    }

    func applying(_ change: Change, expected: Int, confirmed: Bool, now: Date, in context: JournalContext) throws -> Self {
        guard confirmed else { throw JournalIssue.needsConfirmation }
        guard context.profile == profile else { throw JournalIssue.wrongProfile }
        guard !context.archived else { throw JournalIssue.archived }
        guard !deleted else { throw JournalIssue.deleted }
        guard expected == revision, revision < Int.max, now >= modified else { throw JournalIssue.stale }
        switch change {
        case .delete:
            return try Self(id: id, profile: profile, revision: revision + 1, created: created,
                            modified: now, deleted: true, draft: draft)
        case .migrate(let confirmedVersion, let entry):
            // Check all historical links before changing only the versioned form.
            // An ordinary edit still requires its original schema in JournalContext.
            try context.check(draft, prior: draft)
            guard let original = draft.form, let target = context.templates[original.version.templateID]
            else { throw JournalIssue.missingLink }
            var next = draft
            next.form = try original.checkedTransfer(to: target, confirmedVersion: confirmedVersion, proposed: entry)
            guard context.files.isSuperset(of: next.attachmentIDs.union(target.current.defaultPhotoIDs))
            else { throw JournalIssue.missingLink }
            return try Self(id: id, profile: profile, revision: revision + 1, created: created,
                            modified: now, deleted: false, draft: next)
        case .edit(let replacement):
            try context.check(replacement, prior: draft)
            if replacement == draft { return self }
            return try Self(id: id, profile: profile, revision: revision + 1, created: created,
                            modified: now, deleted: false, draft: replacement)
        }
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: data.decode(UUID.self, forKey: .id), profile: data.decode(UUID.self, forKey: .profile),
                      revision: data.decode(Int.self, forKey: .revision), created: data.decode(Date.self, forKey: .created),
                      modified: data.decode(Date.self, forKey: .modified), deleted: data.decode(Bool.self, forKey: .deleted),
                      draft: data.decode(JournalDraft.self, forKey: .draft))
    }
}
