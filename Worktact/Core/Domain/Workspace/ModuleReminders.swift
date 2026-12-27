import Foundation

/// Per-profile opt-ins, independent of module visibility, the Today cards and OS authorization.
struct ModuleReminderOptions: Codable, Equatable, Sendable {
    var tasks = false
    var checklists = false
    var payments = false
    var sound = false
}

/// Extract only an opaque identifier and the UTC trigger time from a system response.
/// Neither is authority to open an editor. Resolve both against committed data.
struct ModuleReminderTap: Equatable, Sendable {
    let id: String
    let fire: Date
}

enum ModuleReminderRoute: Equatable, Sendable {
    case form(profile: UUID, template: UUID, shift: UUID)
    case checklist(ChecklistKey)
    case payment(profile: UUID)

    var profile: UUID {
        switch self {
        case .form(let profile, _, _), .payment(let profile): profile
        case .checklist(let key): key.profile
        }
    }
}

struct ModuleReminderRequest: Equatable, Identifiable, Sendable {
    enum Kind: Sendable { case task, checklist, payment }

    static let workPrefix = "worktact.workspace."
    static let payPrefix = "worktact.pay."
    static func owns(_ id: String) -> Bool { id.hasPrefix(workPrefix) || id.hasPrefix(payPrefix) }

    let id: String
    let kind: Kind
    let fire: Date
    let sound: Bool

    /// The OS calendar adapter schedules whole seconds. Never move a request earlier.
    var tap: ModuleReminderTap {
        ModuleReminderTap(id: id, fire: Date(timeIntervalSinceReferenceDate: fire.timeIntervalSinceReferenceDate.rounded(.up)))
    }

    fileprivate init(id: String, kind: Kind, fire: Date, sound: Bool) {
        self.id = id
        self.kind = kind
        self.fire = fire
        self.sound = sound
    }
}

enum ModuleReminders {
    enum Origin: Hashable, Sendable {
        case actual(UUID)
        case occurrence(OccurrenceKey)

        var key: String {
            switch self {
            case .actual(let id): id.uuidString
            case .occurrence(let key): key.storageKey
            }
        }
    }

    enum Warning: Equatable, Sendable {
        case work(profile: UUID, origin: Origin, rule: UUID, WorkspaceReminder.Batch.Warning)
        case pay(profile: UUID, calendar: UUID, PayReminder.Batch.Warning)
    }

    struct Batch: Equatable, Sendable {
        let requests: [ModuleReminderRequest]
        let warnings: [Warning]
    }

    static func project(
        state: FoundationState, tracking: TrackingSnapshot,
        workspaces: [UUID: WorkspaceSnapshot], books: [UUID: PayBook],
        options: [UUID: ModuleReminderOptions] = [:], until: Date, capacity: Int = 60
    ) throws -> Batch {
        guard capacity >= 0, let window = WorkInterval(start: tracking.asOf, end: until),
              window.seconds <= 366 * 86_400 else { throw TrackingError.invalidWindow }
        try state.validate()
        var result = Projection(limit: min(capacity, 60), window: window, tap: nil)
        if capacity > 0 {
            try result.collect(state, tracking, workspaces, books, options)
        }
        return Batch(requests: result.nearest, warnings: result.warnings)
    }

    /// Re-project just the original trigger second. A changed destination, disabled rule,
    /// stale shift, hidden module or archived profile cannot launch a different editor.
    static func resolve(
        _ tap: ModuleReminderTap, state: FoundationState, tracking: TrackingSnapshot,
        workspaces: [UUID: WorkspaceSnapshot], books: [UUID: PayBook],
        options: [UUID: ModuleReminderOptions] = [:]
    ) throws -> ModuleReminderRoute? {
        let value = tap.fire.timeIntervalSinceReferenceDate
        guard ModuleReminderRequest.owns(tap.id), tap.id.utf8.count <= 512,
              value.isFinite, value.rounded() == value, tap.fire <= tracking.asOf,
              WorkCalendar(timeZone: .gmt).localDay(containing: tap.fire) != nil,
              let window = WorkInterval(start: tap.fire.addingTimeInterval(-1), end: tap.fire.addingTimeInterval(1))
        else { return nil }
        try state.validate()
        var replay = Projection(limit: 2, window: window, tap: tap)
        try replay.collect(state, tracking, workspaces, books, options)
        return replay.destination
    }

    /// Recover at-start work even without notification permission. Re-read the key in
    /// WorkspaceWriter.start inside the transaction. No synthetic shift IDs are persisted.
    static func missingShiftRuns(
        state: FoundationState, tracking: TrackingSnapshot, workspaces: [UUID: WorkspaceSnapshot]
    ) throws -> [ChecklistKey] {
        try state.validate()
        guard state.preferences.modules.contains(.workspace) else { return [] }
        var missing = Set<ChecklistKey>()
        for profile in state.active {
            guard let snapshot = workspaces[profile.id] else { continue }
            let index = try Index(snapshot, profile: profile)
            for shift in tracking.shifts where shift.profile == profile.id {
                try Task.checkCancellation()
                try shift.validate()
                guard case let .working(start, deadline) = shift.phase,
                      start <= tracking.asOf, shift.modified <= tracking.asOf,
                      deadline.map({ $0 > tracking.asOf }) ?? true else { continue }
                for (template, automatic) in index.checklists where automatic {
                    let key = index.checklist(template, shift: shift.id)
                    if index.completed[key] == nil { missing.insert(key) }
                }
            }
        }
        return missing.sorted {
            $0.profile == $1.profile ? $0.storageKey < $1.storageKey : $0.profile.uuidString < $1.profile.uuidString
        }
    }

    private struct Index {
        let profile: UUID
        let forms: Set<UUID>
        let checklists: [UUID: Bool]
        let completed: [ChecklistKey: Bool]

        init(_ snapshot: WorkspaceSnapshot, profile: WorkProfile) throws {
            guard snapshot.profile == profile.id, snapshot.zone == TimeZone(identifier: profile.zone)
            else { throw TrackingError.wrongProfile }
            self.profile = profile.id
            forms = Set(snapshot.forms.filter { !$0.archived }.map(\.id))
            checklists = Dictionary(uniqueKeysWithValues: snapshot.checklists.filter { !$0.archived }.map {
                ($0.id, $0.current.schema.atShiftStart)
            })
            completed = Dictionary(uniqueKeysWithValues: snapshot.runs.map { ($0.id, $0.completed) })
        }

        func checklist(_ template: UUID, shift: UUID) -> ChecklistKey {
            let automatic = ChecklistKey(profile: profile, template: template, source: .shift(shift))
            let manual = ChecklistKey(profile: profile, template: template, source: .prompted(shift))
            // Keep a prior occurrence through a template change. All retries and
            // reminder rules for the same template and shift use the same key.
            if completed[automatic] != nil { return automatic }
            if completed[manual] != nil { return manual }
            return checklists[template] == true ? automatic : manual
        }
    }

    private struct Projection {
        let limit: Int
        let window: WorkInterval
        let tap: ModuleReminderTap?
        var destination: ModuleReminderRoute?
        var warnings = [Warning]()
        var candidates = [String: ModuleReminderRequest]()

        var nearest: [ModuleReminderRequest] {
            Array(candidates.values.sorted {
                $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire
            }.prefix(limit))
        }

        mutating func add(_ request: ModuleReminderRequest, key: String, route: ModuleReminderRoute?) {
            guard request.tap.fire < window.end else { return }
            if let tap {
                if request.tap == tap { destination = route }
                return
            }
            if let prior = candidates[key],
               prior.fire < request.fire || (prior.fire == request.fire && prior.id <= request.id) { return }
            candidates[key] = request
            if candidates.count > limit * 2 {
                let keep = Set(nearest.map(\.id))
                candidates = candidates.filter { keep.contains($0.value.id) }
            }
        }

        mutating func collect(
            _ state: FoundationState, _ tracking: TrackingSnapshot,
            _ workspaces: [UUID: WorkspaceSnapshot], _ books: [UUID: PayBook],
            _ options: [UUID: ModuleReminderOptions]
        ) throws {
            let modules = state.preferences.modules
            for profile in state.active {
                try Task.checkCancellation()
                let id = profile.id
                guard let choice = options[id] else { continue }
                if modules.contains(.earnings), choice.payments, let book = books[id],
                   tap?.id.hasPrefix(ModuleReminderRequest.payPrefix + id.uuidString + ".") ?? true {
                    guard book.profile == id else { throw TrackingError.wrongProfile }
                    if let calendar = book.calendars.last {
                        // Only the live calendar schedules alerts. The old ones remain in history.
                        let batch = try PayReminder.project(calendar, profile: id, now: window.start,
                                                            until: window.end, capacity: tap == nil ? limit : .max)
                        warnings += batch.warnings.map { .pay(profile: id, calendar: calendar.id, $0) }
                        for row in batch.requests {
                            let request = ModuleReminderRequest(id: row.id, kind: .payment, fire: row.fire, sound: choice.sound)
                            add(request, key: row.id, route: .payment(profile: id))
                        }
                    }
                }
                if modules.contains(.workspace), choice.tasks || choice.checklists, let snapshot = workspaces[id],
                   tap?.id.hasPrefix(ModuleReminderRequest.workPrefix + id.uuidString + ".") ?? true {
                    let index = try Index(snapshot, profile: profile)
                    let rules = snapshot.reminders.filter {
                        guard $0.enabled else { return false }
                        switch $0.destination {
                        case .form(let id): return choice.tasks && index.forms.contains(id)
                        case .checklist(let id): return choice.checklists && index.checklists[id] != nil
                        }
                    }
                    guard !rules.isEmpty else { continue }
                    try work(profile: id, tracking: tracking, scheduleEnabled: modules.contains(.schedule),
                             rules: rules, index: index, sound: choice.sound)
                }
            }
        }

        mutating func work(
            profile: UUID, tracking: TrackingSnapshot, scheduleEnabled: Bool,
            rules: [WorkspaceReminder.Rule], index: Index, sound: Bool
        ) throws {
            var seen = Set<UUID>()
            var linked = Set<OccurrenceKey>()
            for item in tracking.shifts where item.profile == profile {
                try Task.checkCancellation()
                try item.validate()
                guard seen.insert(item.id).inserted else { throw TrackingError.duplicate }
                if let source = item.planned?.id, !linked.insert(source).inserted { throw TrackingError.duplicate }
                guard item.modified <= tracking.asOf else { continue }
                let start: Date
                let stop: Date?
                switch item.phase {
                case .working(let first, let last):
                    start = first
                    stop = last
                case .finished(let span) where tap != nil:
                    start = span.start
                    stop = span.end
                default: continue
                }
                guard start < window.end, stop.map({ $0 > window.start }) ?? true else { continue }
                let shift = WorkspaceReminder.Shift(profile: profile, id: item.id, zone: item.zone, start: start, end: stop)
                let origin = item.planned.map { Origin.occurrence($0.id) } ?? .actual(item.id)
                try emit(shift, origin: origin, actual: item.id, rules: rules, index: index, sound: sound)
            }
            // Project future automatic starts from the existing resolver window.
            // A tap must first reconcile attendance and resolve to a real shift.
            guard tap == nil, scheduleEnabled, let policy = tracking.policies[profile],
                  let consent = policy.consent else { return }
            try policy.validate()
            guard policy.profile == profile else { throw TrackingError.wrongProfile }
            guard consent.decidedAt <= tracking.asOf else { return }
            var planned = [OccurrenceKey: PlannedPeriod]()
            for plan in tracking.periods where plan.id.profile == profile && !linked.contains(plan.id) {
                try Task.checkCancellation()
                guard plan.span.start > tracking.asOf, plan.span.start >= consent.firstStart,
                      plan.span.start < window.end else { continue }
                if let known = planned.updateValue(plan, forKey: plan.id) {
                    guard known == plan else { throw TrackingError.duplicate }
                    continue
                }
                // The calculation accepts a UUID. Only the full occurrence key is
                // exposed outside this calculation, never a period UUID as an actual.
                let periodID: UUID
                switch plan.id.origin {
                case .rule(_, _, _, let period): periodID = period
                case .extra(let id): periodID = id
                }
                let shift = WorkspaceReminder.Shift(profile: profile, id: periodID, zone: plan.zone,
                                                     start: plan.span.start, end: plan.span.end)
                try emit(shift, origin: .occurrence(plan.id), actual: nil, rules: rules, index: index, sound: sound)
            }
        }

        mutating func emit(
            _ shift: WorkspaceReminder.Shift, origin: Origin, actual: UUID?,
            rules: [WorkspaceReminder.Rule], index: Index, sound: Bool
        ) throws {
            let prefix = ModuleReminderRequest.workPrefix + shift.profile.uuidString + "." + origin.key + "."
            if let tap, !tap.id.hasPrefix(prefix) { return }
            for rule in rules {
                try Task.checkCancellation()
                let target: String
                let kind: ModuleReminderRequest.Kind
                let route: ModuleReminderRoute?
                switch rule.destination {
                case .form(let id):
                    target = "form." + id.uuidString
                    kind = .task
                    route = actual.map { .form(profile: shift.profile, template: id, shift: $0) }
                case .checklist(let id):
                    target = "list." + id.uuidString
                    kind = .checklist
                    let key = actual.map { index.checklist(id, shift: $0) }
                    if let key, index.completed[key] == true { continue }
                    route = key.map(ModuleReminderRoute.checklist)
                }
                let rulePrefix = prefix + rule.id.uuidString + "." + target + "."
                if let tap, !tap.id.hasPrefix(rulePrefix) { continue }
                let batch = try WorkspaceReminder.project(rule, shift: shift, now: window.start,
                                                          until: window.end, capacity: limit)
                warnings += batch.warnings.map { .work(profile: shift.profile, origin: origin, rule: rule.id, $0) }
                for row in batch.requests {
                    let request = ModuleReminderRequest(id: rulePrefix + row.key, kind: kind,
                                                        fire: row.fire, sound: sound)
                    // Two explicit rules can point to one action in the same OS second.
                    let slot = prefix + target + "." + String(request.tap.fire.timeIntervalSinceReferenceDate)
                    add(request, key: slot, route: route)
                }
            }
        }
    }
}
