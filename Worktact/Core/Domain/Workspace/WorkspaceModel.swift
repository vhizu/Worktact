import Foundation
import Observation

enum WorkspaceSection: Hashable { case journal, forms, checklists }

struct WorkspaceDraftReview: Sendable {
    let snapshot: WorkspaceSnapshot
    let head: JournalRecord?
}

protocol WorkspaceDraftReading: Sendable {
    func reviewDraft(_ owner: UUID, launch: WorkspaceLaunch, record: UUID?) async throws -> WorkspaceDraftReview
}

/// A read-only offer to choose from current shift history. No other
/// elements of the frozen record editor are refreshed by accepting it.
struct WorkspaceShiftReview: Equatable, Sendable {
    fileprivate let requestID: UUID
    fileprivate let editor: UUID
    fileprivate let selection: UUID?
    let generation: Int
    let linked: WorkspaceShift?
}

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
    private var base: WorkspaceSnapshot
    private var choiceGeneration: Int
    private var lookup: UUID?
    private(set) var unavailableChoice: UUID?
    private(set) var staleChoice = false
    private(set) var snapshot: WorkspaceSnapshot
    let initial: Date
    let editor: Editor

    init(snapshot: WorkspaceSnapshot, initial: Date, editor: Editor) {
        self.base = snapshot
        self.choiceGeneration = snapshot.generation
        self.snapshot = snapshot
        self.initial = initial
        self.editor = editor
    }

    fileprivate func advanceFilterChoices(to next: WorkspaceSnapshot) {
        guard case .filters = editor, next.profile == base.profile, next.archived == base.archived,
              next.generation > choiceGeneration else { return }
        choiceGeneration = next.generation
        clearLookup()
    }

    /// Only a deliberate selection on the refreshed filter page can replace
    /// an existing label. Keep all other references and the draft generation.
    func select(_ row: WorkspaceShift, from page: WorkspaceHistoryPage<WorkspaceShift>? = nil) throws {
        if let page {
            guard page.profile == base.profile, page.generation == choiceGeneration, page.rows.contains(row)
            else { throw JournalIssue.stale }
        }
        try checkLink(row)
        // A reopened filter may still contain a pinned label from an older
        // generation even when this page is as new as the editor.
        let replacing: Bool
        if case .filters = editor, page != nil { replacing = true }
        else {
            guard !snapshot.shifts.contains(where: { $0.id == row.id && $0 != row && !base.shifts.contains($0) })
            else { throw JournalIssue.stale }
            replacing = false
        }
        let next = try base.including(shift: row, replacingChoice: replacing)
        if replacing && next.shifts.count == base.shifts.count { base = next }
        snapshot = next
        clearLookup()
    }

    fileprivate func accept(_ row: WorkspaceShift, page: WorkspaceHistoryPage<WorkspaceShift>?,
                            review: WorkspaceShiftReview) throws {
        if let page {
            guard page.profile == base.profile, page.generation == review.generation, page.rows.contains(row)
            else { throw JournalIssue.stale }
        } else {
            guard row == review.linked else { throw JournalIssue.stale }
        }
        try checkLink(row)
        let next = try base.including(shift: row, replacingChoice: true)
        if next.shifts.count == base.shifts.count { base = next }
        snapshot = next
        clearLookup()
    }

    private func checkLink(_ row: WorkspaceShift) throws {
        if case .record(let prior, _, _) = editor, row.skipped, prior?.draft.shift != row.id {
            throw JournalIssue.missingLink
        }
    }

    private func clearLookup() {
        lookup = nil
        unavailableChoice = nil
        staleChoice = false
    }

    /// A late label read must never replace the row explicitly selected in
    /// the history sheet, or display an error for a different selection.
    func resolveChoice(_ id: UUID?, generation: Int,
                       load: @MainActor (UUID, Int, UUID) async throws -> WorkspaceShift) async {
        guard generation == choiceGeneration, !Task.isCancelled else { return }
        clearLookup()
        guard let id, !snapshot.shifts.contains(where: { $0.id == id }) else { return }
        let requestID = UUID()
        lookup = requestID
        defer { if lookup == requestID { lookup = nil } }
        do {
            let row = try await load(snapshot.profile, generation, id)
            guard lookup == requestID, !Task.isCancelled else { return }
            guard row.id == id else { throw JournalIssue.missingLink }
            try loadMissingChoice(row, generation: generation)
        } catch {
            guard lookup == requestID, !Task.isCancelled else { return }
            unavailableChoice = id
            staleChoice = WorkspaceProblem.explain(error) == .stale
        }
    }

    func loadMissingChoice(_ row: WorkspaceShift, generation: Int) throws {
        guard generation == choiceGeneration else { throw JournalIssue.stale }
        guard !snapshot.shifts.contains(where: { $0.id == row.id }) else { return }
        try checkLink(row)
        snapshot = try base.including(shift: row)
        clearLookup()
    }

    /// Restrict a retry to the open editor and its original object. Never
    /// carry a destructive confirmation across a change of generation.
    func reviewScope(for change: WorkspaceChange) throws -> (launch: WorkspaceLaunch, record: UUID?) {
        switch (editor, change) {
        case let (.record(row, _, _), .record(id, previous, draft)) where row == previous:
            return (.note(shift: draft.shift), id)
        case let (.record(row?, _, _), .migrate(previous, _, _)) where row == previous:
            return (.note(shift: row.draft.shift), row.id)
        case let (.item(kind, item), .catalog(previous, next)) where item == previous && kind == next.kind:
            return (.journal, nil)
        case let (.template(item, copy), .form(previous, _)) where (copy ? nil : item) == previous:
            return (.journal, nil)
        case let (.checklist(item), .checklist(previous, _)) where item == previous:
            return (.journal, nil)
        case let (.run(run, creating), .run(previous, next))
            where (creating ? nil : run) == previous && run.id == next.id:
            return (.run(run.id), nil)
        case let (.reminder(item), .reminder(previous, .some)) where item == previous:
            return (.journal, nil)
        default: throw JournalIssue.stale
        }
    }

    /// Normal validation allows editing a historical record against a
    /// superseded template. Retrying has a stronger condition: the user
    /// must still be acting on exactly the references seen when editing.
    func check(_ change: WorkspaceChange, against review: WorkspaceDraftReview) throws {
        let next = review.snapshot
        guard !snapshot.archived, !next.archived else { throw JournalIssue.archived }
        guard next.profile == snapshot.profile, next.profileName == snapshot.profileName,
              next.zone == snapshot.zone else { throw JournalIssue.stale }

        func unchanged<T: Identifiable & Equatable>(_ id: T.ID, in before: [T], and after: [T]) throws {
            guard let item = before.first(where: { $0.id == id }),
                  after.first(where: { $0.id == id }) == item else { throw JournalIssue.stale }
        }
        func checkLinks(_ draft: JournalDraft) throws {
            if let id = draft.shift { try unchanged(id, in: snapshot.shifts, and: next.shifts) }
            for link in [draft.category, draft.object?.reference].compactMap({ $0 }) {
                try unchanged(link.id, in: snapshot.catalog, and: next.catalog)
            }
            if let id = draft.form?.version.templateID { try unchanged(id, in: snapshot.forms, and: next.forms) }
        }
        switch change {
        case let .record(_, previous, draft):
            guard previous == review.head else { throw JournalIssue.stale }
            try checkLinks(draft)
        case let .migrate(previous, _, _):
            guard previous == review.head else { throw JournalIssue.stale }
            try checkLinks(previous.draft)
        case .form:
            if case .template(let original?, _) = editor {
                try unchanged(original.id, in: snapshot.forms, and: next.forms)
            }
        case .run(_, let run):
            try unchanged(run.id.template, in: snapshot.checklists, and: next.checklists)
            switch run.id.source {
            case .shift(let id), .prompted(let id): try unchanged(id, in: snapshot.shifts, and: next.shifts)
            default: break
            }
        case .reminder(_, let value?):
            switch value.destination {
            case .form(let id): try unchanged(id, in: snapshot.forms, and: next.forms)
            case .checklist(let id): try unchanged(id, in: snapshot.checklists, and: next.checklists)
            }
        case .catalog, .checklist: break // Previous value checked by validate(in:).
        case .delete, .reminder(_, nil): throw JournalIssue.stale
        }
    }
}

enum WorkspaceProblem: Error, Equatable, Sendable {
    case stale, missing, archived, required, invalid, failed, busy

    static func explain(_ error: Error) -> Self {
        switch error {
        case let issue as WorkspaceProblem:
            issue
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

/// A prepared export belongs to one successful read, including the store
/// instance. Even a reload of the same revision requires a new approval.
struct WorkspaceRead: Hashable, Sendable {
    let generation: Int
    let retry: UUID
    let profile: UUID
    let store: UUID

    func current(revision: Int, store: UUID, retry: UUID, failed: Bool) -> Self? {
        guard !failed, revision == generation, self.store == store, self.retry == retry else { return nil }
        return self
    }
}

@MainActor @Observable
final class WorkspaceModel {
    private(set) var snapshot: WorkspaceSnapshot
    private(set) var filters: WorkspaceFilters
    private(set) var pages: WorkspacePages {
        didSet { if pages.request != oldValue.request { journalExport = nil } }
    }
    private(set) var reading = false
    private(set) var saving = false
    private(set) var profileActive = true
    private(set) var readFailure: WorkspaceProblem?
    var notice: WorkspaceProblem?
    var section = WorkspaceSection.journal {
        didSet { if section != oldValue { journalExport = nil } }
    }
    var sheet: WorkspaceSheet? {
        didSet {
            if sheet !== oldValue { invalidatePendingActions() }
        }
    }

    /// A suspended operation cannot assume the user stayed in this profile
    /// and editor just because both are visible again when it resumes.
    private var actionScope = UUID()

    private func invalidatePendingActions() {
        actionScope = UUID()
        shiftReviewID = nil
        journalExport = nil
    }
    var search = "" {
        didSet { if search != oldValue { journalExport = nil } }
    }

    // A repeated export of the same page is a new user action. A late
    // completion must not replace the new file or inherit its approval.
    enum Export: Equatable {
        case preparing(UUID)
        case reviewing(UUID)
    }
    private(set) var journalExport: Export? {
        didSet { if journalExport == nil { exportSource = nil } }
    }
    private var exportSource: WorkspaceRead?

    var preparingExport: UUID? {
        if case .preparing(let id) = journalExport { return id }
        return nil
    }

    func canExportJournal(_ source: WorkspaceRead?) -> Bool {
        source?.profile == snapshot.profile && source?.generation == snapshot.generation &&
            profileActive && snapshot.profile == pages.query.profile && snapshot.generation == pages.generation &&
            sheet == nil && section == .journal && search == filters.text && pages.page != nil
    }

    func beginExport(_ source: WorkspaceRead?) {
        guard canExportJournal(source), journalExport == nil else { return }
        exportSource = source
        journalExport = .preparing(UUID())
    }

    func refreshExport(_ source: WorkspaceRead?) {
        if exportSource != source { journalExport = nil }
    }

    func cancelExport(_ stage: Export) {
        if journalExport == stage { journalExport = nil }
    }

    private func matchesExport(_ stage: Export, source: WorkspaceRead?) -> Bool {
        guard journalExport == stage else { return false }
        guard source == exportSource, canExportJournal(source) else {
            journalExport = nil
            return false
        }
        return true
    }

    func reviewExport(_ id: UUID, source: WorkspaceRead?) -> Bool {
        guard matchesExport(.preparing(id), source: source) else { return false }
        journalExport = .reviewing(id)
        return true
    }

    func approveExport(_ id: UUID, source: WorkspaceRead?) -> Bool {
        guard matchesExport(.reviewing(id), source: source) else { return false }
        journalExport = nil
        return true
    }

    let clock: any WorkClock
    private let gateway: any WorkspaceGateway
    private var shiftReviewID: UUID?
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
                if let linked, snapshot.shifts.contains(where: { $0.id == linked && !$0.skipped }),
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
                    (shift.map { snapshot.allowsNewRecordLink(to: $0) } ?? true)
            }
        case .run(let run, let creating):
            if creating {
                available = (try? WorkspaceChange.run(previous: nil, value: run).validate(in: snapshot)) != nil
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

    /// Keep an older run's shift in the frozen editor, too. The normal page
    /// holds only recent shifts and cannot serve as a comparison for it.
    func openRun(_ run: ChecklistRun, from page: WorkspaceHistoryPage<ChecklistRun>,
                 loading: @MainActor (UUID, Int, UUID) async throws -> WorkspaceShift) async {
        guard profileActive, sheet == nil, !saving, !Task.isCancelled else { return }
        guard page.profile == snapshot.profile, run.version.profile == page.profile,
              page.generation == snapshot.generation, page.rows.contains(run)
        else { notice = .stale; return }
        let scope = actionScope
        do {
            var linked: WorkspaceShift?
            switch run.source {
            case .shift(let id), .prompted(let id):
                if !snapshot.shifts.contains(where: { $0.id == id }) {
                    let row = try await loading(page.profile, page.generation, id)
                    guard row.profile == page.profile, row.id == id else { throw JournalIssue.stale }
                    linked = row
                }
            default: break
            }
            try Task.checkCancellation()
            guard actionScope == scope else { throw JournalIssue.stale }
            presentRun(run, from: page, linked: linked)
        } catch {
            if !Task.isCancelled && profileActive && sheet == nil { notice = WorkspaceProblem.explain(error) }
        }
    }

    func openRun(_ run: ChecklistRun, from page: WorkspaceHistoryPage<ChecklistRun>) {
        presentRun(run, from: page, linked: nil)
    }

    private func presentRun(_ run: ChecklistRun, from page: WorkspaceHistoryPage<ChecklistRun>, linked: WorkspaceShift?) {
        guard profileActive, sheet == nil, !saving else { return }
        guard page.profile == snapshot.profile, page.generation == snapshot.generation, page.rows.contains(run)
        else { notice = .stale; return }
        do {
            let source = try snapshot.including(shift: linked, run: run)
            sheet = WorkspaceSheet(snapshot: source, initial: clock.now(), editor: .run(run, creating: false))
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    func reviewShifts(in editor: WorkspaceSheet, selection: UUID?) async throws -> WorkspaceShiftReview {
        let original = editor.snapshot
        guard profileActive, !saving, sheet === editor, case .record(let previous, _, _) = editor.editor,
              let reader = gateway as? any WorkspaceDraftReading else { throw JournalIssue.stale }
        let requestID = UUID()
        shiftReviewID = requestID
        let review = try await reader.reviewDraft(original.profile, launch: .note(shift: selection), record: previous?.id)
        try Task.checkCancellation()
        let current = review.snapshot
        guard shiftReviewID == requestID, profileActive, !saving, sheet === editor, current.profile == original.profile,
              current.profileName == original.profileName, current.zone == original.zone,
              !current.archived, !original.archived, review.head == previous,
              current.generation >= snapshot.generation, current.generation > original.generation,
              current.generation < Int.max else { throw JournalIssue.stale }
        let linked = current.shifts.first {
            $0.id == selection && (!$0.skipped || $0.id == previous?.draft.shift)
        }
        return WorkspaceShiftReview(requestID: requestID, editor: editor.id, selection: selection, generation: current.generation, linked: linked)
    }

    func acceptShift(_ row: WorkspaceShift, page: WorkspaceHistoryPage<WorkspaceShift>?,
                     review: WorkspaceShiftReview, in editor: WorkspaceSheet, selection: UUID?) throws {
        guard profileActive, !saving, sheet === editor, editor.id == review.editor,
              review.requestID == shiftReviewID,
              editor.snapshot.profile == snapshot.profile, review.generation >= snapshot.generation,
              selection == review.selection else { throw JournalIssue.stale }
        try editor.accept(row, page: page, review: review)
        shiftReviewID = nil
    }

    func newEntry(shift: UUID?, form: FormTemplate? = nil) {
        if let shift, !snapshot.allowsNewRecordLink(to: shift) {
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
        sheet?.advanceFilterChoices(to: next)
        resetSearchResults()
    }

    /// A presenter may change profiles while an editor is open. Keep the
    /// original draft visible but block writes until its profile is current.
    func selecting(_ profile: UUID) {
        profileActive = profile == snapshot.profile
        if !profileActive {
            invalidatePendingActions()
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
            try replaceFilters(proposed, locale: locale, selected: selected)
        } catch { notice = WorkspaceProblem.explain(error) }
    }

    /// A filter is a read, including in an archive. Recheck just its active
    /// conditions so an unrelated write cannot strand the open draft. A
    /// reset has no links and never needs an old shift or the previous zone.
    func apply(_ proposed: WorkspaceFilters, from editor: WorkspaceSheet, locale: Locale,
               loading: @MainActor (UUID, Int, UUID) async throws -> WorkspaceShift) async -> WorkspaceProblem? {
        let shown = editor.snapshot
        let scope = actionScope
        let current = snapshot
        guard profileActive, current.profile == shown.profile else { return .missing }
        guard sheet === editor, case .filters = editor.editor, shown.archived == current.archived,
              !proposed.useDates || shown.zone == current.zone else { return .stale }
        do {
            let request = try proposed.query(in: shown, locale: locale)
            var items = [request.category].compactMap { $0 }
            if case .linked(let id) = request.object { items.append(id) }
            for id in items {
                guard let row = shown.catalog.first(where: { $0.id == id }), current.catalog.contains(row)
                else { throw JournalIssue.stale }
            }
            if let id = request.template {
                guard let form = shown.forms.first(where: { $0.id == id }), current.forms.contains(form)
                else { throw JournalIssue.stale }
            }
            var selected: WorkspaceShift?
            if case .linked(let id) = request.shift {
                let fresh: WorkspaceShift
                if let row = current.shifts.first(where: { $0.id == id }) {
                    fresh = row
                } else {
                    fresh = try await loading(current.profile, current.generation, id)
                }
                guard fresh.id == id, fresh.profile == current.profile,
                      shown.shifts.contains(fresh), editor.snapshot.shifts.contains(fresh)
                else { throw JournalIssue.stale }
                selected = fresh
            }
            try Task.checkCancellation()
            guard actionScope == scope, profileActive, sheet === editor, snapshot.generation == current.generation
            else { throw JournalIssue.stale }
            try replaceFilters(proposed, locale: locale, selected: selected)
            return nil
        } catch { return WorkspaceProblem.explain(error) }
    }

    private func replaceFilters(_ proposed: WorkspaceFilters, locale: Locale, selected: WorkspaceShift?) throws {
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
        guard !saving else { return .busy }
        guard snapshot.profile == base.profile, snapshot.generation == base.generation,
              snapshot.generation < Int.max
        else { return WorkspaceProblem.explain(JournalIssue.stale) }
        saving = true
        defer { saving = false }
        do {
            let source = sheet?.snapshot ?? snapshot
            guard source.profile == snapshot.profile, source.generation == snapshot.generation
            else { throw JournalIssue.stale }
            try await submit(change, using: source)
            return nil
        } catch { return WorkspaceProblem.explain(error) }
    }

    /// Only the explicit review action calls this path. The original sheet
    /// stays frozen even if the read, the comparison or the transaction fails.
    func recheckAndSave(_ change: WorkspaceChange, in editor: WorkspaceSheet) async -> WorkspaceProblem? {
        guard profileActive, snapshot.profile == editor.snapshot.profile else { return .missing }
        guard !saving, sheet === editor, let reader = gateway as? any WorkspaceDraftReading else { return .stale }
        saving = true
        defer { saving = false }
        do {
            let original = editor.snapshot
            let approvalScope = actionScope
            let scope = try editor.reviewScope(for: change)
            try change.validate(in: original)
            let review = try await reader.reviewDraft(original.profile, launch: scope.launch, record: scope.record)
            try Task.checkCancellation()
            let fresh = review.snapshot
            guard approvalScope == actionScope, profileActive, sheet === editor, original == editor.snapshot,
                  fresh.generation >= snapshot.generation, fresh.generation > original.generation,
                  fresh.generation < Int.max else { throw JournalIssue.stale }
            try editor.check(change, against: review)
            try await submit(change, using: fresh)
            return nil
        } catch { return WorkspaceProblem.explain(error) }
    }

    private func submit(_ change: WorkspaceChange, using source: WorkspaceSnapshot) async throws {
        try change.validate(in: source)
        try Task.checkCancellation()
        let updated = try await gateway.save(change, profile: source.profile, generation: source.generation)
        guard updated.profile == source.profile, updated.generation > source.generation else {
            throw JournalIssue.stale
        }
        receive(updated)
    }
}
