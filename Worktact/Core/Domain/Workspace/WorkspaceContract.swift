import Foundation

/// A profile-scoped adapter owns storage, authorization and the actual write transaction.
/// Reads use a bounded scan and a cursor issued by JournalQuery for this generation.
/// Reject stale writes and missing links inside the transaction. Return the committed
/// snapshot with an advanced generation, including new versions and changed runs.
protocol WorkspaceGateway: Sendable {
    func page(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) async throws -> JournalQuery.Page
    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot
}

enum WorkspaceLaunch: Equatable, Sendable {
    case journal
    case note(shift: UUID?)
    case form(template: UUID, shift: UUID?)
    case run(ChecklistKey)
}

struct WorkspaceShift: Identifiable, Equatable, Sendable {
    let id: UUID
    let profile: UUID
    let title: String
    var skipped = false
}

/// Include archived catalog/template references, the applicable shift choices and
/// the current run window. Journal history is read separately via the cursor API.
struct WorkspaceSnapshot: Equatable, Sendable {
    let profile: UUID
    let profileName: String
    let zone: TimeZone
    let generation: Int
    let shifts: [WorkspaceShift]
    let suggestedShift: UUID?
    let catalog: [JournalItem]
    let forms: [FormTemplate]
    let checklists: [ChecklistTemplate]
    let templateTitles: WorkspaceTemplateTitles
    let runs: [ChecklistRun]
    let reminders: [WorkspaceReminder.Rule]
    let archived: Bool
    let formHistory: [FormVersion]
    let checklistHistory: [ChecklistVersion]

    init(
        profile: UUID, profileName: String, zone: TimeZone, generation: Int,
        shifts: [WorkspaceShift] = [], suggestedShift: UUID? = nil, catalog: [JournalItem] = [],
        forms: [FormTemplate] = [], checklists: [ChecklistTemplate] = [],
        runs: [ChecklistRun] = [], reminders: [WorkspaceReminder.Rule] = [], archived: Bool = false,
        formHistory: [FormVersion] = [], checklistHistory: [ChecklistVersion] = []
    ) throws {
        func unique<T: Identifiable>(_ rows: [T]) -> Bool { Set(rows.map(\.id)).count == rows.count }
        guard generation >= 0, !profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !profileName.utf8.contains(0), TimeZone.supportsWorkIdentifier(zone.identifier),
              unique(shifts), unique(catalog), unique(forms), unique(checklists), unique(runs), unique(reminders),
              Set(runs.map { $0.id.storageKey }).count == runs.count,
              suggestedShift.map({ id in shifts.contains { $0.id == id } }) ?? true,
              shifts.allSatisfy({ $0.title.isFormLabel }) else { throw JournalIssue.invalid }
        guard shifts.allSatisfy({ $0.profile == profile }), catalog.allSatisfy({ $0.profile == profile }),
              formHistory.allSatisfy({ $0.profileID == profile }), checklistHistory.allSatisfy({ $0.profile == profile }),
              forms.allSatisfy({ $0.current.profileID == profile }),
              checklists.allSatisfy({ $0.current.profile == profile }),
              runs.allSatisfy({ $0.version.profile == profile }),
              reminders.allSatisfy({ $0.profile == profile }) else { throw JournalIssue.wrongProfile }
        try reminders.forEach { try $0.validate() }
        self.profile = profile
        self.profileName = profileName
        self.zone = zone
        self.generation = generation
        self.shifts = shifts
        self.suggestedShift = suggestedShift
        self.catalog = catalog
        self.forms = forms
        self.checklists = checklists
        templateTitles = WorkspaceTemplateTitles(forms: forms, checklists: checklists)
        self.runs = runs
        self.reminders = reminders
        self.archived = archived
        guard unique(formHistory), unique(checklistHistory) else { throw JournalIssue.invalid }
        self.formHistory = formHistory
        self.checklistHistory = checklistHistory
    }

    /// A skipped shift can be viewed in history but cannot own a new link.
    func allowsNewRecordLink(to id: UUID) -> Bool {
        shifts.contains { $0.id == id && !$0.skipped }
    }

    func available(_ destination: WorkspaceReminder.Destination) -> Bool {
        switch destination {
        case .form(let id): forms.contains { $0.id == id && !$0.archived }
        case .checklist(let id): checklists.contains { $0.id == id && !$0.archived }
        }
    }
}

enum WorkspaceChange: Equatable, Sendable {
    case record(id: UUID, previous: JournalRecord?, draft: JournalDraft)
    case migrate(previous: JournalRecord, confirmedVersion: UUID, entry: FormEntry)
    case delete(JournalRecord)
    case catalog(previous: JournalItem?, value: JournalItem)
    case form(previous: FormTemplate?, value: FormTemplate)
    case checklist(previous: ChecklistTemplate?, value: ChecklistTemplate)
    case run(previous: ChecklistRun?, value: ChecklistRun)
    case reminder(previous: WorkspaceReminder.Rule?, value: WorkspaceReminder.Rule?)

    /// Check immutable inputs before dispatch. The storage adapter must independently
    /// resolve actual head revisions, shift links and staged attachment ownership.
    func validate(in source: WorkspaceSnapshot) throws {
        switch self {
        case .record(let id, let previous, let draft):
            try draft.validate(profile: source.profile)
            if let previous {
                guard previous.id == id, previous.profile == source.profile, !previous.deleted
                else { throw JournalIssue.stale }
            }
            if let shift = draft.shift, previous?.draft.shift != shift,
               !source.allowsNewRecordLink(to: shift) {
                throw JournalIssue.missingLink
            }
            for (next, old) in [(draft.category, previous?.draft.category),
                                (draft.object?.reference, previous?.draft.object?.reference)] {
                if let next, next != old, !source.catalog.contains(where: { $0.reference == next && !$0.archived }) {
                    throw JournalIssue.stale
                }
            }
            if let old = previous?.draft.form {
                guard draft.form?.id == old.id, draft.form?.version == old.version else { throw JournalIssue.stale }
            } else if let form = draft.form {
                guard source.forms.contains(where: { !$0.archived && $0.current == form.version })
                else { throw JournalIssue.stale }
            }
        case .migrate(let previous, let confirmedVersion, let entry):
            guard !source.archived else { throw JournalIssue.archived }
            guard previous.profile == source.profile, !previous.deleted, let original = previous.draft.form,
                  let target = source.forms.first(where: { $0.id == original.version.templateID })
            else { throw JournalIssue.stale }
            _ = try original.checkedTransfer(to: target, confirmedVersion: confirmedVersion, proposed: entry)
        case .delete(let old):
            guard old.profile == source.profile, !old.deleted else { throw JournalIssue.wrongProfile }
        case .catalog(let previous, let item):
            guard item.profile == source.profile, source.catalog.first(where: { $0.id == item.id }) == previous
            else { throw JournalIssue.stale }
            if let previous {
                let next = try previous.updating(item.detail, archived: item.archived, expected: previous.revision)
                guard next == item else { throw JournalIssue.stale }
            } else if item.revision != 1 || item.archived { throw JournalIssue.invalid }
        case .form(let previous, let template):
            guard template.current.profileID == source.profile,
                  template.current == previous?.current || template.current.id != previous?.current.id,
                  source.forms.first(where: { $0.id == template.id }) == previous else { throw JournalIssue.stale }
            try template.current.schema.validate()
            try Self.checkVersion(previous?.current.number, new: template.current.number,
                                  unchanged: previous?.current == template.current, archived: previous?.archived,
                                  nowArchived: template.archived)
        case .checklist(let previous, let template):
            guard template.current.profile == source.profile,
                  template.current == previous?.current || template.current.id != previous?.current.id,
                  source.checklists.first(where: { $0.id == template.id }) == previous else { throw JournalIssue.stale }
            try template.current.schema.validate()
            try Self.checkVersion(previous?.current.sequence, new: template.current.sequence,
                                  unchanged: previous?.current == template.current, archived: previous?.archived,
                                  nowArchived: template.archived)
        case .run(let previous, let run):
            guard run.version.profile == source.profile,
                  source.runs.first(where: { $0.id.storageKey == run.id.storageKey }) == previous,
                  previous.map({ $0.id == run.id }) ?? true else { throw ChecklistIssue.stale }
            try run.version.check(run.source, created: run.created)
            if let previous {
                guard run.version == previous.version, run.created == previous.created,
                      run.modified >= previous.modified, run.revision > previous.revision
                else { throw ChecklistIssue.stale }
            } else {
                if case .prompted(let id) = run.source,
                   !source.shifts.contains(where: { $0.id == id && !$0.skipped }) {
                    throw JournalIssue.missingLink
                }
                guard !run.source.isAutomaticallyCreated,
                      source.checklists.contains(where: { !$0.archived && $0.current == run.version })
                else { throw ChecklistIssue.inactive }
            }
        case .reminder(let previous, let rule):
            guard let id = rule?.id ?? previous?.id, source.reminders.first(where: { $0.id == id }) == previous
            else { throw ChecklistIssue.stale }
            if let rule {
                try rule.validate()
                guard rule.profile == source.profile,
                      source.available(rule.destination) || (!rule.enabled && rule.destination == previous?.destination)
                else { throw ChecklistIssue.inactive }
                guard rule != previous else { throw ChecklistIssue.stale }
            }
        }
    }

    private static func checkVersion(_ old: Int?, new: Int, unchanged: Bool, archived: Bool?, nowArchived: Bool) throws {
        guard let old else {
            guard new == 1, !nowArchived else { throw JournalIssue.invalid }
            return
        }
        if unchanged {
            guard archived != nowArchived else { throw JournalIssue.invalid }
        } else {
            guard archived == false, !nowArchived, old < Int.max, new == old + 1 else { throw JournalIssue.stale }
        }
    }
}
