import Foundation

/// Pickers for civil labels use a fixed neutral day. No picker date is persisted as a shift.
enum WorkspaceCivil {
    static let clock = WorkCalendar(timeZone: .gmt)

    static func date(_ value: WallTime) -> Date {
        let seconds = value.hour * 3600 + value.minute * 60 + value.second
        return Date(timeIntervalSinceReferenceDate: Double(seconds))
    }

    static func date(_ day: LocalDay) -> Date? {
        try? clock.dayInterval(on: day).start
    }

    static func time(_ date: Date, keeping seconds: Int) -> WallTime? {
        guard let selected = clock.wallTime(at: date) else { return nil }
        return WallTime(hour: selected.hour, minute: selected.minute, second: seconds)
    }
}

struct WorkspaceChecklistDraft: Equatable, Sendable {
    enum Repeat: Hashable, Sendable { case interval, weekdays }
    let original: ChecklistTemplate?
    let zone: String
    var schema: ChecklistDraft
    var scheduled: Bool
    var mode = Repeat.interval
    var interval = "1"
    var weekdays = [Int]()
    var first: LocalDay?
    var slots = [ChecklistSchedule.Slot]()

    init(previous: ChecklistTemplate?, zone: TimeZone, now: Date) {
        original = previous
        let initial = previous?.current.schema ?? ChecklistDraft(title: "", items: [])
        schema = initial
        scheduled = initial.schedule != nil
        self.zone = initial.schedule?.zone ?? zone.identifier
        first = initial.schedule?.first ?? WorkCalendar(timeZone: zone).localDay(containing: now)
        if let schedule = initial.schedule {
            slots = schedule.slots
            switch schedule.rhythm {
            case .every(let days): interval = String(days)
            case .weekdays(let days):
                mode = .weekdays
                weekdays = days
            }
        }
    }

    func schedule() throws -> ChecklistSchedule? {
        guard scheduled else { return nil }
        guard let first else { throw ChecklistIssue.invalidSchedule }
        let rhythm: ChecklistSchedule.Rhythm
        switch mode {
        case .interval:
            guard interval.utf8.allSatisfy({ (48...57).contains($0) }),
                  let days = Int(interval), days > 0 else { throw ChecklistIssue.invalidSchedule }
            rhythm = .every(days: days)
        case .weekdays:
            rhythm = .weekdays(weekdays)
        }
        let plan = ChecklistSchedule(zone: zone, first: first, rhythm: rhythm, slots: slots)
        try plan.validate()
        return plan
    }

    func proposal() throws -> ChecklistDraft {
        var draft = schema
        draft.schedule = try schedule()
        try draft.validate()
        return draft
    }

    /// The first applicable date is at most six civil days after the anchor.
    func preview() throws -> [ChecklistSchedule.Due] {
        guard let plan = try schedule() else { return [] }
        for offset in 0..<7 {
            guard let day = plan.first.adding(days: offset) else { throw ChecklistIssue.invalidSchedule }
            let slots = try plan.due(on: day)
            if !slots.isEmpty { return slots }
        }
        throw ChecklistIssue.invalidSchedule
    }

    func change(in snapshot: WorkspaceSnapshot) throws -> WorkspaceChange {
        let draft = try proposal()
        var next: ChecklistTemplate
        if let original {
            next = original
            try next.publish(draft, basedOn: original.current.id)
        } else {
            next = try ChecklistTemplate(profile: snapshot.profile, schema: draft)
        }
        let result = WorkspaceChange.checklist(previous: original, value: next)
        try result.validate(in: snapshot)
        return result
    }
}

struct WorkspaceReminderDraft: Equatable, Sendable {
    enum Target: Hashable, Sendable { case checklist, form }
    enum Timing: Hashable, Sendable { case after, recurring, before, daily }

    let id: UUID
    let original: WorkspaceReminder.Rule?
    var enabled = true
    var target = Target.checklist
    var checklist: UUID?
    var form: UUID?
    var mode = Timing.after
    var duration = ""
    var time: WallTime?

    init(previous: WorkspaceReminder.Rule?, zone: TimeZone, now: Date) {
        id = previous?.id ?? UUID()
        original = previous
        time = WorkCalendar(timeZone: zone).wallTime(at: now)
        guard let previous else { return }
        enabled = previous.enabled
        switch previous.destination {
        case .checklist(let id): checklist = id
        case .form(let id): target = .form; form = id
        }
        switch previous.timing {
        case .afterStart(let seconds): duration = DurationInput.render(seconds)
        case .beforeEnd(let seconds): mode = .before; duration = DurationInput.render(seconds)
        case .every(let seconds): mode = .recurring; duration = DurationInput.render(seconds)
        case .daily(let value): mode = .daily; time = value
        }
    }

    var destination: WorkspaceReminder.Destination? {
        switch target {
        case .checklist: checklist.map(WorkspaceReminder.Destination.checklist)
        case .form: form.map(WorkspaceReminder.Destination.form)
        }
    }

    func timing() throws -> WorkspaceReminder.Timing {
        if mode == .daily {
            guard let time else { throw ChecklistIssue.invalidSchedule }
            return .daily(time)
        }
        guard let seconds = try DurationInput.parse(duration) else { throw ChecklistIssue.invalidSchedule }
        switch mode {
        case .after: return .afterStart(seconds: seconds)
        case .before: return .beforeEnd(seconds: seconds)
        case .recurring where seconds > 0: return .every(seconds: seconds)
        default: throw ChecklistIssue.invalidSchedule
        }
    }

    func change(in snapshot: WorkspaceSnapshot) throws -> WorkspaceChange {
        guard let destination else { throw ChecklistIssue.wrongTarget }
        let rule = try WorkspaceReminder.Rule(
            id: id, profile: snapshot.profile, enabled: enabled, destination: destination, timing: timing()
        )
        let proposed = WorkspaceChange.reminder(previous: original, value: rule)
        try proposed.validate(in: snapshot)
        return proposed
    }
}
