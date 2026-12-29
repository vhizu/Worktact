import Foundation

struct WorkspaceFilters: Equatable, Sendable {
    /// Reselecting a corrected shift can change its label without changing
    /// the linked ID. Freeze only that row when the user opens the filter.
    struct Baseline: Sendable {
        private let filters: WorkspaceFilters
        private let choice: WorkspaceShift?

        init(_ value: WorkspaceFilters, in snapshot: WorkspaceSnapshot) {
            filters = value
            choice = value.shiftMode == .linked ? snapshot.shifts.first { $0.id == value.shift } : nil
        }

        func hasChanges(_ draft: WorkspaceFilters, in snapshot: WorkspaceSnapshot) -> Bool {
            if filters != draft { return true }
            guard let choice, let selected = snapshot.shifts.first(where: { $0.id == choice.id }) else { return false }
            return selected != choice
        }
    }

    enum ShiftMode: Hashable, Sendable { case all, outside, linked }
    enum ObjectMode: Hashable, Sendable { case all, none, selected, free }

    var text = ""
    var oldestFirst = false
    var shiftMode = ShiftMode.all
    var shift: UUID?
    var objectMode = ObjectMode.all
    var object: UUID?
    var freeName = ""
    var category: UUID?
    var template: UUID?
    var useDates = false
    var first: Date
    var last: Date

    init(today: Date) {
        first = today
        last = today
    }

    var active: Bool {
        oldestFirst || shiftMode != .all || objectMode != .all || category != nil || template != nil || useDates
    }

    func query(in snapshot: WorkspaceSnapshot, locale: Locale) throws -> JournalQuery {
        var query = JournalQuery(profile: snapshot.profile)
        query.order = oldestFirst ? .oldest : .newest
        query.locale = locale
        query.text = text
        query.category = category
        query.template = template
        switch shiftMode {
        case .all: break
        case .outside: query.shift = .outside
        case .linked:
            guard let shift, snapshot.shifts.contains(where: { $0.id == shift }) else { throw JournalIssue.missingLink }
            query.shift = .linked(shift)
        }
        switch objectMode {
        case .all: break
        case .none: query.object = .none
        case .selected:
            guard let object, snapshot.catalog.contains(where: { $0.id == object && $0.kind == .object })
            else { throw JournalIssue.missingLink }
            query.object = .linked(object)
        case .free:
            guard freeName.isFormLabel else { throw JournalIssue.invalid }
            query.object = .free(freeName)
        }
        if let category, !snapshot.catalog.contains(where: { $0.id == category && $0.kind == .category }) {
            throw JournalIssue.missingLink
        }
        if let template, !snapshot.forms.contains(where: { $0.id == template }) { throw JournalIssue.missingLink }
        if useDates {
            let clock = WorkCalendar(timeZone: snapshot.zone)
            guard let start = clock.localDay(containing: first), let end = clock.localDay(containing: last), start <= end
            else { throw JournalIssue.invalid }
            query.range = try clock.coverage(from: start, through: end)
        }
        return query
    }
}

/// Retain one bounded result page and lightweight positions. A page can be empty
/// even when the adapter has more records to scan.
struct WorkspacePages: Sendable {
    let query: JournalQuery
    let generation: Int
    private(set) var cursor: JournalQuery.Cursor?
    private(set) var page: JournalQuery.Page?
    private(set) var request = UUID()
    private var back = [JournalQuery.Cursor?]()

    init(query: JournalQuery, generation: Int) {
        self.query = query
        self.generation = generation
    }

    var hasPrevious: Bool { !back.isEmpty }

    mutating func next() {
        guard let next = page?.next else { return }
        back.append(cursor)
        cursor = next
        reload()
    }

    mutating func previous() {
        guard !back.isEmpty else { return }
        cursor = back.removeLast()
        reload()
    }

    mutating func reload() {
        page = nil
        request = UUID()
    }

    @concurrent func accepting(_ loaded: JournalQuery.Page, for requestID: UUID) async throws -> Self {
        var checked = self
        try checked.receive(loaded, for: requestID)
        return checked
    }

    mutating func receive(_ loaded: JournalQuery.Page, for requestID: UUID) throws {
        guard request == requestID else { throw JournalIssue.stale }
        let rows = loaded.records
        guard Set(rows.map(\.id)).count == rows.count else { throw JournalIssue.invalidOrder }
        let verified = try query.page(from: rows, generation: generation, after: cursor, limit: .max, scanLimit: .max)
        guard verified.records == rows else { throw JournalIssue.invalid }
        if let next = loaded.next {
            _ = try query.page(from: [JournalRecord](), generation: generation, after: next, limit: 1, scanLimit: 1)
            if let cursor {
                guard query.order == .oldest ? next.position > cursor.position : next.position < cursor.position
                else { throw JournalIssue.invalidOrder }
            }
            if let last = rows.last {
                let boundary = JournalQuery.Position(last)
                guard query.order == .oldest ? next.position >= boundary : next.position <= boundary
                else { throw JournalIssue.invalidOrder }
            }
        }
        page = loaded
    }
}

struct WorkspaceRecordDraft: Equatable, Sendable {
    enum ObjectMode: Hashable, Sendable { case none, selected, free }
    enum DowntimeMode: Hashable, Sendable { case none, end, duration }

    let id: UUID
    let original: JournalRecord?
    var value: JournalDraft
    var objectMode = ObjectMode.none
    var object: JournalReference?
    var freeName = ""
    var downtimeMode = DowntimeMode.none
    var start: Date
    var end: Date
    var duration = ""
    var invalidDate = false
    var invalidStart = false
    var invalidEnd = false

    init(
        previous: JournalRecord?, zone: TimeZone, shift: UUID?, now: Date,
        id: UUID = UUID()
    ) {
        self.id = previous?.id ?? id
        original = previous
        let draft = previous?.draft ?? JournalDraft(occurred: now, zone: zone.identifier, shift: shift)
        value = draft
        switch draft.object {
        case .selected(let ref):
            objectMode = .selected
            object = ref
        case .free(let label):
            objectMode = .free
            freeName = label
        case nil: break
        }
        start = draft.downtime?.start ?? draft.occurred
        end = draft.downtime?.end ?? draft.occurred
        if let span = draft.downtime {
            downtimeMode = .end
            if let seconds = Int(exactly: span.seconds) { duration = DurationInput.render(seconds) }
        }
    }

    var zone: TimeZone { TimeZone(identifier: value.zone) ?? .gmt }

    enum InvalidSaveHint: Equatable, Sendable {
        case objectField, missingContent, unchanged, reviewValues
    }

    /// Only consulted after change(in:) has declined a save. A catalog
    /// selection already has a precise warning next to its control.
    var invalidSaveHint: InvalidSaveHint {
        if objectMode == .selected && object == nil { return .objectField }
        guard let next = try? proposed() else { return .reviewValues }
        if next == original?.draft { return .unchanged }
        return next.hasEntryContent ? .reviewValues : .missingContent
    }

    func proposed() throws -> JournalDraft {
        guard !invalidDate, downtimeMode == .none || !invalidStart,
              downtimeMode != .end || !invalidEnd else { throw JournalIssue.invalid }
        var draft = value
        switch objectMode {
        case .none: draft.object = nil
        case .selected:
            guard let object else { throw JournalIssue.missingLink }
            draft.object = .selected(object)
        case .free:
            guard freeName.isFormLabel else { throw JournalIssue.invalid }
            draft.object = .free(freeName)
        }
        switch downtimeMode {
        case .none: draft.downtime = nil
        case .end:
            guard let span = WorkInterval(start: start, end: end) else { throw JournalIssue.invalid }
            draft.downtime = span
        case .duration:
            guard let seconds = try DurationInput.parse(duration), seconds > 0, let exact = Double(exactly: seconds)
            else { throw JournalIssue.invalid }
            try draft.setDowntime(start: start, seconds: exact)
        }
        return draft
    }

    func change(in snapshot: WorkspaceSnapshot) throws -> WorkspaceChange {
        let next = try proposed()
        guard next != original?.draft else { throw JournalIssue.invalid }
        let change = WorkspaceChange.record(id: id, previous: original, draft: next)
        try change.validate(in: snapshot)
        return change
    }

    /// Validate the complete edit before replacing any part of the local draft.
    /// The saved entry retains the original ID and schema, even after a template is archived.
    mutating func accept(
        source: FormEntrySource, answers: [FormAnswer], in snapshot: WorkspaceSnapshot
    ) throws {
        guard source.version.profileID == snapshot.profile else { throw JournalIssue.wrongProfile }
        try Task.checkCancellation()
        switch source {
        case .new(let version):
            guard value.form == nil, original?.draft.form == nil,
                  let template = snapshot.forms.first(where: { $0.current == version && !$0.archived })
            else { throw JournalIssue.stale }
            value.form = try template.makeEntry(answers, basedOn: version.id)
        case .editing(let entry):
            guard value.form == entry else { throw JournalIssue.stale }
            value.form = try entry.replacingAnswers(answers)
        }
    }

    @concurrent func applying(
        _ source: FormEntrySource, answers: [FormAnswer], in snapshot: WorkspaceSnapshot
    ) async throws -> Self {
        var revised = self
        try revised.accept(source: source, answers: answers, in: snapshot)
        return revised
    }
}

/// Preserve subsecond timestamps until a user changes the selected civil second.
enum WorkspaceInstant {
    static func input(date: Date, zone: TimeZone, invalid: Bool) -> FormInputValue {
        let previous = FormClockInput.seed(.dateTime, now: date, zone: zone)
        if invalid { return .invalidClock(previous: previous) }
        return previous.map(FormInputValue.selected) ?? .invalidClock(previous: nil)
    }

    static func resolve(_ input: FormInputValue, prior: Date, zone: TimeZone) -> Date? {
        guard case .selected(.dateTime(let seconds, let identifier)) = input,
              identifier == zone.identifier, FormGregorian.instants.contains(seconds) else { return nil }
        let exact = Double(seconds)
        return prior.timeIntervalSince1970.rounded(.down) == exact ? prior : Date(timeIntervalSince1970: exact)
    }
}
