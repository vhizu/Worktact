import Foundation
import Observation

enum WorkspaceSection: Hashable { case journal, forms, checklists }

@MainActor @Observable final class WorkspaceSheet: Identifiable {
    enum Editor {
        case record(JournalRecord?, shift: UUID?, form: FormTemplate?)
        case item(JournalReference.Kind, JournalItem?)
        case filters
        case template(FormTemplate?, copy: Bool)
        case checklist(ChecklistTemplate?)
        case run(ChecklistRun, creating: Bool)
        case reminder(WorkspaceReminder.Rule?)
    }
    nonisolated let id = UUID()
    private let base: WorkspaceSnapshot
    private(set) var snapshot: WorkspaceSnapshot
    let initial: Date
    let editor: Editor

    init(snapshot: WorkspaceSnapshot, initial: Date, editor: Editor) {
        self.base = snapshot
        self.snapshot = snapshot
        self.initial = initial
        self.editor = editor
    }

    func select(_ row: WorkspaceShift) throws {
        snapshot = try base.including(shift: row)
    }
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
    private var activeRead: UUID?
    private var filterFailure: WorkspaceProblem?
    private var filterZone: TimeZone
    private var filterShift: WorkspaceShift?

    init(snapshot: WorkspaceSnapshot, gateway: any WorkspaceGateway, clock: any WorkClock) {
        self.snapshot = snapshot
        filterZone = snapshot.zone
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
            if let run = snapshot.runs.first(where: { $0.id == key }) {
                open(.run(run, creating: false))
            } else {
                // A template can be published after the current shift began.
                // Only an explicit action may open a new linked draft then.
                let linked: UUID?
                switch key.source {
                case .prompted(let id), .shift(let id): linked = id
                default: linked = nil
                }
                if let linked, snapshot.shifts.contains(where: { $0.id == linked }),
                   key.profile == snapshot.profile, let list = snapshot.checklists.first(where: { $0.id == key.template }),
                   let run = try? list.start(ChecklistKey(profile: key.profile, template: key.template, source: .prompted(linked)),
                                             at: clock.now(), basedOn: list.current.id, existing: nil) {
                    open(.run(run, creating: true))
                } else {
                    notice = WorkspaceProblem.explain(JournalIssue.missingLink)
                }
            }
        }
    }

    func open(_ editor: WorkspaceSheet.Editor) {
        guard profileActive, sheet == nil, !saving else { return }
        let available: Bool
        switch editor {
        case .record(let entry, let shift, let form):
            if let entry {
                available = entry.profile == snapshot.profile && !entry.deleted && form == nil
            } else {
                available = (form.map { !$0.archived && snapshot.forms.contains($0) } ?? true) &&
                    (shift.map { key in snapshot.shifts.contains { $0.id == key } } ?? true)
            }
        case .run(let run, let creating):
            if creating {
                available = snapshot.checklists.contains { !$0.archived && $0.current == run.version }
            } else {
                available = snapshot.runs.contains(run)
            }
        case .item(let kind, let item):
            available = item.map { $0.kind == kind && snapshot.catalog.contains($0) } ?? true
        case .template(let item, _):
            available = item.map { snapshot.forms.contains($0) } ?? true
        case .checklist(let item):
            available = item.map { snapshot.checklists.contains($0) } ?? true
        case .reminder(let item):
            available = item.map { snapshot.reminders.contains($0) } ?? true
        case .filters:
            available = true
        }
        guard available else { notice = .stale; return }
        do {
            var source = snapshot
            if case .filters = editor { source = try snapshot.including(shift: filterShift) }
            sheet = WorkspaceSheet(snapshot: source, initial: clock.now(), editor: editor)
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func openRun(_ run: ChecklistRun, from page: WorkspaceHistoryPage<ChecklistRun>) {
        guard profileActive, sheet == nil, !saving else { return }
        guard page.profile == snapshot.profile, page.generation == snapshot.generation, page.rows.contains(run)
        else { notice = .stale; return }
        do {
            let source = try snapshot.including(run: run)
            sheet = WorkspaceSheet(snapshot: source, initial: clock.now(), editor: .run(run, creating: false))
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func newEntry(shift: UUID?, form: FormTemplate? = nil) {
        if let shift, !snapshot.shifts.contains(where: { $0.id == shift }) {
            notice = WorkspaceProblem.explain(JournalIssue.missingLink)
            return
        }
        open(.record(nil, shift: shift, form: form))
    }

    func begin(_ list: ChecklistTemplate) {
        guard profileActive, !list.archived, snapshot.checklists.contains(list) else {
            notice = .stale
            return
        }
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
        if !profileActive {
            activeRead = nil
            reading = false
        }
    }

    private func resetSearchResults() {
        activeRead = nil
        reading = false
        do {
            var revised = filters
            if revised.useDates, filterZone != snapshot.zone {
                let old = WorkCalendar(timeZone: filterZone)
                let next = WorkCalendar(timeZone: snapshot.zone)
                guard let first = old.localDay(containing: filters.first),
                      let last = old.localDay(containing: filters.last) else { throw JournalIssue.invalid }
                revised.first = try next.dayInterval(on: first).start
                revised.last = try next.dayInterval(on: last).start
            }
            let source = try snapshot.including(shift: filterShift)
            let query = try revised.query(in: source, locale: pages.query.locale)
            if let id = filterShift?.id { filterShift = source.shifts.first { $0.id == id } }
            filters = revised
            filterZone = snapshot.zone
            pages = WorkspacePages(query: query, generation: snapshot.generation)
            filterFailure = nil
        } catch {
            // An archived or unavailable scope must not broaden a search.
            pages = WorkspacePages(query: pages.query, generation: snapshot.generation)
            filterFailure = WorkspaceProblem.explain(error)
        }
        readFailure = filterFailure
    }

    func apply(_ proposed: WorkspaceFilters, locale: Locale) {
        do {
            let selected: WorkspaceShift?
            if proposed.shiftMode == .linked, let id = proposed.shift {
                let presented = sheet?.snapshot
                guard presented == nil || (presented?.generation == snapshot.generation && presented?.profile == snapshot.profile)
                else { throw JournalIssue.stale }
                selected = (presented ?? snapshot).shifts.first { $0.id == id }
                    ?? (filterShift?.id == id ? filterShift : nil)
            } else { selected = nil }
            let query = try proposed.query(in: snapshot.including(shift: selected), locale: locale)
            filterShift = selected
            pages = WorkspacePages(query: query, generation: snapshot.generation)
            filters = proposed
            filterZone = snapshot.zone
            filterFailure = nil
            activeRead = nil
            search = proposed.text
            readFailure = nil
            reading = false
            section = .journal
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func submit(locale: Locale) {
        // Text search must not reinterpret an invalid original civil date
        // or clear a missing link. Only the filter editor can replace it.
        guard filterFailure == nil else { notice = filterFailure; return }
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
        guard profileActive, pages.page == nil, filterFailure == nil else { return }
        let request = pages.request
        let operation = UUID()
        activeRead = operation
        reading = true
        readFailure = nil
        defer {
            if activeRead == operation {
                reading = false
                activeRead = nil
            }
        }
        do {
            let page = try await gateway.page(pages.query, after: pages.cursor, generation: pages.generation)
            try Task.checkCancellation()
            guard activeRead == operation, request == pages.request else { return }
            let verified = try await pages.accepting(page, for: request)
            try Task.checkCancellation()
            guard activeRead == operation, profileActive, request == pages.request else { return }
            pages = verified
        } catch {
            if !Task.isCancelled && activeRead == operation && profileActive && request == pages.request {
                readFailure = WorkspaceProblem.explain(error)
            }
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
            let source = sheet?.snapshot ?? snapshot
            guard source.profile == snapshot.profile, source.generation == snapshot.generation
            else { throw JournalIssue.stale }
            try change.validate(in: source)
            let updated = try await gateway.save(change, profile: base.profile, generation: base.generation)
            guard updated.profile == base.profile, updated.generation > base.generation else {
                throw JournalIssue.stale
            }
            receive(updated)
            return nil
        } catch { return WorkspaceProblem.explain(error) }
    }
}
