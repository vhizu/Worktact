import Foundation

enum JournalIssue: Error, Equatable, Sendable {
    case invalid, stale, archived, missingLink, wrongProfile, needsConfirmation, deleted, invalidOrder
}

/// A record keeps its original name even after a rename or archive.
struct JournalReference: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case object, category }
    let id: UUID
    let profile: UUID
    let kind: Kind
    let revision: Int
    let title: String

    func validate(_ expected: Kind, owner: UUID) throws {
        guard profile == owner else { throw JournalIssue.wrongProfile }
        guard kind == expected, title.isFormLabel, revision > 0 else { throw JournalIssue.invalid }
    }
}

struct JournalItem: Identifiable, Equatable, Codable, Sendable {
    struct Detail: Equatable, Codable, Sendable {
        var title: String
        var group: String?
        var notes = ""
        var files = [UUID]()
    }

    let id: UUID
    let profile: UUID
    let kind: JournalReference.Kind
    let detail: Detail
    let revision: Int
    let archived: Bool

    var reference: JournalReference {
        JournalReference(id: id, profile: profile, kind: kind, revision: revision, title: detail.title)
    }

    init(id: UUID, profile: UUID, kind: JournalReference.Kind, detail: Detail,
         revision: Int = 1, archived: Bool = false) throws {
        guard revision > 0, detail.title.isFormLabel, detail.group?.isFormLabel != false,
              !detail.notes.utf8.contains(0), Set(detail.files).count == detail.files.count,
              kind == .object || (detail.files.isEmpty && detail.group == nil)
        else { throw JournalIssue.invalid }
        self.id = id
        self.profile = profile
        self.kind = kind
        self.detail = detail
        self.revision = revision
        self.archived = archived
    }

    func updating(_ replacement: Detail, archived: Bool, expected: Int) throws -> Self {
        guard expected == revision, revision < Int.max else { throw JournalIssue.stale }
        guard !self.archived || detail == replacement else { throw JournalIssue.archived }
        if detail == replacement, self.archived == archived { return self }
        return try Self(id: id, profile: profile, kind: kind, detail: replacement,
                        revision: revision + 1, archived: archived)
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: data.decode(UUID.self, forKey: .id), profile: data.decode(UUID.self, forKey: .profile),
                      kind: data.decode(JournalReference.Kind.self, forKey: .kind),
                      detail: data.decode(Detail.self, forKey: .detail),
                      revision: data.decode(Int.self, forKey: .revision), archived: data.decode(Bool.self, forKey: .archived))
    }
}

/// The repository resolves only the referenced rows in the write transaction.
/// IDs of media point to separate protected files, never arbitrary file paths.
struct JournalContext: Sendable {
    let profile: UUID
    var archived = false
    var catalog = [UUID: JournalItem]()
    var shifts = Set<UUID>()
    var files = Set<UUID>()
    var templates = [UUID: FormTemplate]()

    func check(_ item: JournalItem) throws {
        guard item.profile == profile else { throw JournalIssue.wrongProfile }
        guard !archived else { throw JournalIssue.archived }
        guard files.isSuperset(of: item.detail.files) else { throw JournalIssue.missingLink }
    }

    func check(_ draft: JournalDraft, prior: JournalDraft?) throws {
        guard !archived else { throw JournalIssue.archived }
        try draft.validate(profile: profile)
        if let shift = draft.shift, !shifts.contains(shift) { throw JournalIssue.missingLink }
        guard files.isSuperset(of: draft.attachmentIDs) else { throw JournalIssue.missingLink }
        func check(_ ref: JournalReference?, old: JournalReference?) throws {
            guard let ref else { return }
            guard let item = catalog[ref.id], item.profile == profile, item.id == ref.id,
                  item.kind == ref.kind else { throw JournalIssue.missingLink }
            if ref == old {
                guard item.revision > ref.revision || item.reference == ref else { throw JournalIssue.stale }
                return
            }
            guard !item.archived else { throw JournalIssue.archived }
            guard item.reference == ref else { throw JournalIssue.stale }
        }
        try check(draft.category, old: prior?.category)
        try check(draft.object?.reference, old: prior?.object?.reference)
        if let original = prior?.form {
            guard original.id == draft.form?.id, original.version == draft.form?.version else {
                throw JournalIssue.stale
            }
        } else if let form = draft.form {
            guard let template = templates[form.version.templateID], !template.archived,
                  template.current == form.version else { throw JournalIssue.stale }
        }
    }
}
