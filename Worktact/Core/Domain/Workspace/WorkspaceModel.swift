import Foundation
import Observation

enum WorkspaceSection: Hashable { case journal, forms, checklists }

struct WorkspaceSheet: Identifiable {
    enum Editor {
        case record(JournalRecord?, shift: UUID?, form: FormTemplate?)
        case item(JournalReference.Kind, JournalItem?)
        case filters
        case template(FormTemplate?, copy: Bool)
        case checklist(ChecklistTemplate?)
        case run(ChecklistRun, creating: Bool)
        case reminder(WorkspaceReminder.Rule?)
    }
    let id = UUID()
    let snapshot: WorkspaceSnapshot
    let initial: Date
    let editor: Editor
}

enum WorkspaceProblem: Equatable, Sendable {
    case stale, missing, archived, required, invalid, failed

    static func explain(_ error: Error) -> Self {
        switch error {
        case JournalIssue.stale, ChecklistIssue.stale, FormProblem.staleVersion:
            .stale
        case JournalIssue.missingLink, ChecklistIssue.wrongTarget, JournalIssue.wrongProfile:
            .missing
        case JournalIssue.archived, ChecklistIssue.archived, FormProblem.archived, ChecklistIssue.inactive:
            .archived
        case ChecklistIssue.missingRequired:
            .required
        case JournalIssue.invalid, ChecklistIssue.invalidSchedule, ChecklistIssue.malformed:
            .invalid
        default:
            .failed
        }
    }
}

@MainActor @Observable
final class WorkspaceModel {
    private(set) var snapshot: WorkspaceSnapshot
    private(set) var filters: WorkspaceFilters
    private(set) var pages: WorkspacePages
    private(set) var reading = false
    private(set) var saving = false
    private(set) var profileActive = true
    private(set) var readFailure: WorkspaceProblem?
    var notice: WorkspaceProblem?
    var section = WorkspaceSection.journal
    var sheet: WorkspaceSheet?
    var search = ""
    let clock: any WorkClock
    private let gateway: any WorkspaceGateway
    private var launched = false

    init(snapshot: WorkspaceSnapshot, gateway: any WorkspaceGateway, clock: any WorkClock) {
        self.snapshot = snapshot
        self.gateway = gateway
        self.clock = clock
        filters = WorkspaceFilters(today: clock.now())
        pages = WorkspacePages(query: JournalQuery(profile: snapshot.profile), generation: snapshot.generation)
    }

    func start(_ launch: WorkspaceLaunch, locale: Locale) {
        guard !launched else { return }
        launched = true
        apply(filters, locale: locale)
        switch launch {
        case .journal: break
        case .note(let shift): newEntry(shift: shift)
        case .form(let template, let shift):
            guard let form = snapshot.forms.first(where: { $0.id == template && !$0.archived }) else {
                notice = WorkspaceProblem.explain(JournalIssue.archived)
                return
            }
            newEntry(shift: shift, form: form)
        case .run(let key):
            section = .checklists
            guard let run = snapshot.runs.first(where: { $0.id == key }) else {
                notice = WorkspaceProblem.explain(JournalIssue.missingLink)
                return
            }
            open(.run(run, creating: false))
        }
    }

    func open(_ editor: WorkspaceSheet.Editor) {
        guard profileActive, sheet == nil, !saving else { return }
        sheet = WorkspaceSheet(snapshot: snapshot, initial: clock.now(), editor: editor)
    }

    func newEntry(shift: UUID?, form: FormTemplate? = nil) {
        if let shift, !snapshot.shifts.contains(where: { $0.id == shift }) {
            notice = WorkspaceProblem.explain(JournalIssue.missingLink)
            return
        }
        open(.record(nil, shift: shift, form: form))
    }

    func begin(_ list: ChecklistTemplate) {
        do {
            let key = ChecklistKey(profile: snapshot.profile, template: list.id, source: .manual(UUID()))
            let run = try list.start(key, at: clock.now(), basedOn: list.current.id, existing: nil)
            open(.run(run, creating: true))
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func receive(_ next: WorkspaceSnapshot) {
        guard next.profile == snapshot.profile, next.generation > snapshot.generation else { return }
        snapshot = next
        resetSearchResults()
    }

    /// A presenter may change profiles while an editor is open. Keep the
    /// original draft visible but block writes until its profile is current.
    func selecting(_ profile: UUID) {
        profileActive = profile == snapshot.profile
    }

    private func resetSearchResults() {
        pages = WorkspacePages(query: pages.query, generation: snapshot.generation)
        readFailure = nil
        reading = false
    }

    func apply(_ proposed: WorkspaceFilters, locale: Locale) {
        do {
            let query = try proposed.query(in: snapshot, locale: locale)
            pages = WorkspacePages(query: query, generation: snapshot.generation)
            filters = proposed
            search = proposed.text
            readFailure = nil
            reading = false
            section = .journal
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func submit(locale: Locale) {
        var next = filters
        next.text = search
        apply(next, locale: locale)
    }

    func showHistory(_ item: JournalItem, locale: Locale) {
        var next = WorkspaceFilters(today: clock.now())
        if item.kind == .category {
            next.category = item.id
        } else {
            next.objectMode = .selected
            next.object = item.id
        }
        apply(next, locale: locale)
    }

    func previous() { pages.previous() }
    func next() { pages.next() }
    func retry() { pages.reload() }

    func load() async {
        guard profileActive, pages.page == nil else { return }
        let request = pages.request
        reading = true
        readFailure = nil
        defer { if request == pages.request { reading = false } }
        do {
            let page = try await gateway.page(pages.query, after: pages.cursor, generation: pages.generation)
            try Task.checkCancellation()
            guard request == pages.request else { return }
            let verified = try await pages.accepting(page, for: request)
            try Task.checkCancellation()
            guard profileActive, request == pages.request else { return }
            pages = verified
        } catch {
            if !Task.isCancelled && request == pages.request { readFailure = WorkspaceProblem.explain(error) }
        }
    }

    func save(_ change: WorkspaceChange, from base: WorkspaceSnapshot) async -> WorkspaceProblem? {
        guard profileActive else { return .missing }
        guard !saving, snapshot.profile == base.profile, snapshot.generation == base.generation,
              snapshot.generation < Int.max
        else { return WorkspaceProblem.explain(JournalIssue.stale) }
        saving = true
        defer { saving = false }
        do {
            try change.validate(in: snapshot)
            let updated = try await gateway.save(change, profile: base.profile, generation: base.generation)
            guard updated.profile == base.profile, updated.generation > base.generation else {
                throw JournalIssue.stale
            }
            receive(updated)
            return nil
        } catch { return WorkspaceProblem.explain(error) }
    }
}
