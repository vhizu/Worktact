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
    var immediate = false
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
    /// Never exported to the OS. Groups rules for the same action and second.
    let deliverySlot: String
    let fire: Date
    let sound: Bool
    let immediate: Bool
    /// Valid alternatives for this civil slot at the exact start boundary.
    /// These IDs can retain an existing calendar request, never create one.
    fileprivate(set) var coincidentIDs: [String] = []
    fileprivate(set) var retainOnly = false

    /// The OS calendar adapter schedules whole seconds. Never move a request earlier.
    var systemSecond: Date {
        Date(timeIntervalSinceReferenceDate: fire.timeIntervalSinceReferenceDate.rounded(.up))
    }

    var tap: ModuleReminderTap {
        ModuleReminderTap(id: id, fire: immediate ? fire : systemSecond, immediate: immediate)
    }

    fileprivate init(id: String, kind: Kind, fire: Date, sound: Bool, slot: String? = nil, immediate: Bool = false) {
        self.id = id
        self.kind = kind
        deliverySlot = slot ?? id
        self.fire = fire
        self.sound = sound
        self.immediate = immediate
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
        case startCapacity(profile: UUID)
    }

    struct Batch: Equatable, Sendable {
        let requests: [ModuleReminderRequest]
        let warnings: [Warning]

        var startOverflow: Bool {
            warnings.contains { warning in
                if case .startCapacity = warning { return true }
                return false
            }
        }
    }

    /// The inventory includes already elapsed fractional instants only to
    /// validate matching requests that are still pending on the device.
    enum Purpose { case upcoming, scheduling }

    static func project(
        state: FoundationState, tracking: TrackingSnapshot,
        workspaces: [UUID: WorkspaceSnapshot], books: [UUID: PayBook],
        options: [UUID: ModuleReminderOptions] = [:], until: Date, capacity: Int = 60,
        purpose: Purpose = .upcoming, startedShift: UUID? = nil,
        scheduledRun: (ChecklistKey) throws -> ChecklistRun? = { _ in nil }
    ) throws -> Batch {
        guard capacity >= 0, let window = WorkInterval(start: tracking.asOf, end: until),
              window.seconds <= 366 * 86_400 else { throw TrackingError.invalidWindow }
        try state.validate()
        let second = Date(timeIntervalSinceReferenceDate: tracking.asOf.timeIntervalSinceReferenceDate.rounded(.down))
        let includePending = purpose == .scheduling && second < tracking.asOf
        let search = includePending ? WorkInterval(start: second, end: until) ?? window : window
        var result = Projection(limit: min(capacity, 60), window: search, tap: nil)
        if includePending { result.retainThrough = tracking.asOf }
        if purpose == .scheduling, let startedShift,
           let shift = tracking.shifts.first(where: { $0.id == startedShift }),
           shift.source == .manual, shift.revision == 1, shift.created == tracking.asOf,
           case .working(let start, _) = shift.phase, start == shift.created {
            if second == tracking.asOf {
                // Include the exact second for comparison with an already
                // queued checklist. Do not reschedule elapsed triggers.
                let earlier = second.addingTimeInterval(-1)
                guard let boundary = WorkInterval(start: earlier, end: until) else { throw TrackingError.invalidWindow }
                result = Projection(limit: min(capacity, 60), window: boundary, tap: nil)
                result.retainThrough = tracking.asOf
            }
            result.startedShift = startedShift
        }
        if capacity > 0 {
            try result.collect(state, tracking, workspaces, books, options, scheduledRun: scheduledRun)
        }
        return Batch(requests: result.requests, warnings: result.warnings)
    }

    /// Re-project just the original trigger second. A changed destination, disabled rule,
    /// stale shift, hidden module or archived profile cannot launch a different editor.
    static func resolve(
        _ tap: ModuleReminderTap, state: FoundationState, tracking: TrackingSnapshot,
        workspaces: [UUID: WorkspaceSnapshot], books: [UUID: PayBook],
        options: [UUID: ModuleReminderOptions] = [:],
        scheduledRun: (ChecklistKey) throws -> ChecklistRun? = { _ in nil }
    ) throws -> ModuleReminderRoute? {
        let value = tap.fire.timeIntervalSinceReferenceDate
        guard ModuleReminderRequest.owns(tap.id), tap.id.utf8.count <= 512,
              value.isFinite, tap.fire <= tracking.asOf,
              WorkCalendar(timeZone: .gmt).localDay(containing: tap.fire) != nil else { return nil }
        var original = tap
        var startedShift: UUID?
        if tap.immediate {
            // A triggerless response carries delivery time, not the scheduled
            // instant. Recover the immutable anchor, even after cold launch.
            guard let shift = tracking.shifts.first(where: { item in
                let origin = item.planned.map { Origin.occurrence($0.id) } ?? .actual(item.id)
                return tap.id.hasPrefix(ModuleReminderRequest.workPrefix + item.profile.uuidString + "." + origin.key + ".")
            }), shift.source == .manual, shift.created == shift.phase.start, shift.created <= tap.fire
            else { return nil }
            original = ModuleReminderTap(id: tap.id, fire: shift.created, immediate: true)
            startedShift = shift.id
        } else if value.rounded() != value { return nil }
        guard let window = WorkInterval(start: original.fire.addingTimeInterval(-1),
                                        end: original.fire.addingTimeInterval(1)) else { return nil }
        try state.validate()
        var replay = Projection(limit: 2, window: window, tap: original)
        replay.startedShift = startedShift
        try replay.collect(state, tracking, workspaces, books, options, scheduledRun: scheduledRun)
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
                    if index.runs[key] == nil { missing.insert(key) }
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
        let runs: [ChecklistKey: ChecklistRun]
        let schedules: [UUID: Schedule]

        init(_ snapshot: WorkspaceSnapshot, profile: WorkProfile) throws {
            guard snapshot.profile == profile.id, snapshot.zone == TimeZone(identifier: profile.zone)
            else { throw TrackingError.wrongProfile }
            self.profile = profile.id
            forms = Set(snapshot.forms.filter { !$0.archived }.map(\.id))
            checklists = Dictionary(uniqueKeysWithValues: snapshot.checklists.filter { !$0.archived }.map {
                ($0.id, $0.current.schema.atShiftStart)
            })
            runs = Dictionary(uniqueKeysWithValues: snapshot.runs.map { ($0.id, $0) })
            var schedules = [UUID: Schedule]()
            for template in snapshot.checklists where !template.archived {
                if let plan = template.current.schema.schedule {
                    schedules[template.id] = try Schedule(template.current, plan: plan)
                }
            }
            self.schedules = schedules
        }

        func checklist(_ template: UUID, shift: UUID) -> ChecklistKey {
            let automatic = ChecklistKey(profile: profile, template: template, source: .shift(shift))
            let manual = ChecklistKey(profile: profile, template: template, source: .prompted(shift))
            // Keep a prior shift occurrence through a template change.
            // Exact schedule matches take precedence at each individual fire.
            if runs[automatic] != nil { return automatic }
            if runs[manual] != nil { return manual }
            return checklists[template] == true ? automatic : manual
        }
    }

    private struct Schedule {
        let version: ChecklistVersion
        let plan: ChecklistSchedule
        let clock: WorkCalendar
        let slots: [WallTime: ChecklistSchedule.Slot]

        init(_ version: ChecklistVersion, plan: ChecklistSchedule) throws {
            self.version = version
            self.plan = plan
            clock = try plan.validate()
            slots = Dictionary(uniqueKeysWithValues: plan.slots.map { ($0.time, $0) })
        }

        /// Use the schedule's civil day and the first instant in a fold,
        /// exactly as ChecklistEngine does. A rounded OS second is not a match.
        func key(at instant: Date) throws -> ChecklistKey? {
            guard let time = clock.wallTime(at: instant), let slot = slots[time],
                  let day = clock.localDay(containing: instant) else { return nil }
            // Validate the complete plan once at construction. Resolve only
            // the matching wall time here, preserving its rhythm and origin.
            var selected = plan
            selected.slots = [slot]
            guard let due = try selected.due(on: day).first, due.resolution?.date == instant
            else { return nil }
            return ChecklistKey(profile: version.profile, template: version.template, source: due.source)
        }

        /// Once the shift run is complete, only exact schedule hits matter.
        /// Seek those slots instead of walking every interval in a long shift.
        func intervals(_ rule: WorkspaceReminder.Rule, shift: WorkspaceReminder.Shift, window: WorkInterval,
                       accept: (WorkspaceReminder) throws -> Bool) throws {
            guard let range = WorkInterval(start: max(window.start, shift.start),
                                           end: min(window.end, shift.end ?? window.end)) else { return }
            let bounds = try clock.civilBounds(in: range)
            var day = bounds.lowerBound
            while day <= bounds.upperBound {
                try Task.checkCancellation()
                for due in try plan.due(on: day) {
                    guard let fire = due.resolution?.date, range.contains(fire), fire > window.start else { continue }
                    let batch = try WorkspaceReminder.project(rule, shift: shift, now: fire.addingTimeInterval(-1),
                                                              until: fire.addingTimeInterval(1), capacity: 2)
                    if let row = batch.requests.first(where: { $0.fire == fire }), try accept(row) { return }
                }
                guard let next = day.adding(days: 1) else { break }
                day = next
            }
        }
    }

    private struct Projection {
        let limit: Int
        let window: WorkInterval
        let tap: ModuleReminderTap?
        var destination: ModuleReminderRoute?
        var warnings = [Warning]()
        var candidates = [String: ModuleReminderRequest]()

        // Keep the inventory separate so a burst of older requests cannot
        // crowd out the next full set of strictly future alerts.
        var pending = [String: ModuleReminderRequest]()
        var coincident = [String: Set<String>]()
        var retainThrough: Date?
        var startedShift: UUID?
        var immediateSlots = Set<String>()

        var requests: [ModuleReminderRequest] {
            // Every elapsed candidate needs an exact ID match in the OS
            // inventory. Only the strictly future list consumes new slots.
            let rows = Self.nearest(pending, limit: pending.count) + Self.nearest(candidates, limit: limit)
            return rows.map { request in
                guard request.immediate, let ids = coincident[request.deliverySlot] else { return request }
                var updated = request
                updated.coincidentIDs = ids.sorted()
                return updated
            }
        }

        private static func nearest(_ values: [String: ModuleReminderRequest], limit: Int) -> [ModuleReminderRequest] {
            Array(values.values.sorted {
                $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire
            }.prefix(limit))
        }

        mutating func add(_ request: ModuleReminderRequest, key: String, route: ModuleReminderRoute?) {
            guard request.tap.fire < window.end else { return }
            if let tap {
                if request.tap == tap { destination = route }
                return
            }
            if request.retainOnly {
                pending[key] = request
                return
            }
            if !request.immediate, let retainThrough, request.fire <= retainThrough {
                if startedShift != nil, request.kind == .checklist,
                   request.fire == retainThrough, request.systemSecond == retainThrough {
                    coincident[key, default: []].insert(request.id)
                }
                guard request.tap.fire > retainThrough else { return }
                // Two rules can target one action. Only the later rule may
                // have been permitted when the device last scheduled it.
                pending[request.id] = request
            } else {
                Self.record(request, key: key, in: &candidates, limit: limit)
            }
        }

        private static func record(_ request: ModuleReminderRequest, key: String,
                                   in rows: inout [String: ModuleReminderRequest], limit: Int) {
            if let prior = rows[key],
               prior.fire < request.fire || (prior.fire == request.fire && prior.id <= request.id) { return }
            rows[key] = request
            if rows.count > limit * 2 {
                let keep = Set(nearest(rows, limit: limit).map(\.id))
                rows = rows.filter { keep.contains($0.value.id) }
            }
        }

        mutating func collect(
            _ state: FoundationState, _ tracking: TrackingSnapshot,
            _ workspaces: [UUID: WorkspaceSnapshot], _ books: [UUID: PayBook],
            _ options: [UUID: ModuleReminderOptions],
            scheduledRun: (ChecklistKey) throws -> ChecklistRun?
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
                        let batch = try PayReminder.project(calendar, profile: id, now: retainThrough ?? window.start,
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
                             rules: rules, index: index, sound: choice.sound, scheduledRun: scheduledRun)
                }
            }
        }

        mutating func work(
            profile: UUID, tracking: TrackingSnapshot, scheduleEnabled: Bool,
            rules: [WorkspaceReminder.Rule], index: Index, sound: Bool,
            scheduledRun: (ChecklistKey) throws -> ChecklistRun?
        ) throws {
            var seen = Set<UUID>()
            var linked = Set<OccurrenceKey>()
            // Two live manual starts at the same instant each own their forms
            // and shift lists. A civil slot, however, belongs to just one run.
            let otherLiveStart = startedShift != nil && tap == nil && tracking.shifts.contains {
                $0.profile == profile && $0.id != startedShift && $0.source == .manual
                    && $0.created == tracking.asOf && $0.phase.start == tracking.asOf
            }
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
                case .finished(let span) where tap != nil || (retainThrough != nil && span.end <= tracking.asOf):
                    start = span.start
                    stop = span.end
                default: continue
                }
                guard start < window.end, stop.map({ $0 > window.start }) ?? true else { continue }
                let shift = WorkspaceReminder.Shift(profile: profile, id: item.id, zone: item.zone, start: start, end: stop)
                let origin = item.planned.map { Origin.occurrence($0.id) } ?? .actual(item.id)
                try emit(shift, origin: origin, actual: item.id, rules: rules, index: index, sound: sound,
                         sharesStart: otherLiveStart,
                         scheduledRun: scheduledRun)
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
                try emit(shift, origin: .occurrence(plan.id), actual: nil, rules: rules, index: index, sound: sound,
                         scheduledRun: scheduledRun)
            }
        }

        mutating func emit(
            _ shift: WorkspaceReminder.Shift, origin: Origin, actual: UUID?,
            rules: [WorkspaceReminder.Rule], index: Index, sound: Bool, sharesStart: Bool = false,
            scheduledRun: (ChecklistKey) throws -> ChecklistRun?
        ) throws {
            let prefix = ModuleReminderRequest.workPrefix + shift.profile.uuidString + "." + origin.key + "."
            if let tap, !tap.id.hasPrefix(prefix) { return }
            for rule in rules {
                try Task.checkCancellation()
                let target: String
                let kind: ModuleReminderRequest.Kind
                let fallback: ModuleReminderRoute?
                let shiftComplete: Bool
                let schedule: Schedule?
                switch rule.destination {
                case .form(let id):
                    target = "form." + id.uuidString
                    kind = .task
                    fallback = actual.map { .form(profile: shift.profile, template: id, shift: $0) }
                    shiftComplete = false
                    schedule = nil
                case .checklist(let id):
                    target = "list." + id.uuidString
                    kind = .checklist
                    let key = actual.map { index.checklist(id, shift: $0) }
                    shiftComplete = key.flatMap { index.runs[$0]?.completed } == true
                    schedule = index.schedules[id]
                    if shiftComplete && schedule == nil { continue }
                    fallback = key.map(ModuleReminderRoute.checklist)
                }
                let rulePrefix = prefix + rule.id.uuidString + "." + target + "."
                if let tap, !tap.id.hasPrefix(rulePrefix) { continue }
                let immediate = actual != nil && actual == startedShift && rule.timing == .afterStart(seconds: 0)
                var accepted = 0
                func submit(_ row: WorkspaceReminder) throws -> Bool {
                    var identifier = rulePrefix + row.key
                    let route: ModuleReminderRoute?
                    let slot: String
                    var retainOnly = false
                    if let schedule, let key = try schedule.key(at: row.fire) {
                        retainOnly = immediate && sharesStart
                        // Bind the tap to the exact publication and civil slot.
                        // Overlapping shifts may point at the same scheduled run.
                        identifier += ".slot." + schedule.version.id.uuidString + "." + key.storageKey
                        if let tap, tap.id != identifier { return false }
                        if let existing = try index.runs[key] ?? scheduledRun(key) {
                            guard existing.id == key, existing.version == schedule.version,
                                  existing.created == row.fire, !existing.completed else { return false }
                        } else if tap != nil {
                            // Reconciliation owns creation. Never substitute a
                            // prompted run if the scheduled run is still absent.
                            return false
                        }
                        route = .checklist(key)
                        slot = key.profile.uuidString + "." + key.storageKey
                    } else {
                        guard !shiftComplete else { return false }
                        route = fallback
                        slot = prefix + target + "." + String(row.fire.timeIntervalSinceReferenceDate.rounded(.up))
                    }
                    var request = ModuleReminderRequest(id: identifier, kind: kind, fire: row.fire, sound: sound,
                                                        slot: slot, immediate: immediate)
                    request.retainOnly = retainOnly
                    // Two explicit rules can point to one action in the same OS second.
                    // Unlike later reminders, an omitted start won't rotate
                    // back into the scheduling window on the next refresh.
                    if immediate, !retainOnly, tap == nil, immediateSlots.count <= limit,
                       immediateSlots.insert(slot).inserted, immediateSlots.count > limit {
                        warnings.append(.startCapacity(profile: shift.profile))
                    }
                    add(request, key: slot, route: route)
                    if row.fire > (retainThrough ?? window.start) { accepted += 1 }
                    return accepted >= limit
                }
                if shiftComplete, case .every = rule.timing, let schedule {
                    try schedule.intervals(rule, shift: shift, window: window, accept: submit)
                    continue
                }
                // Only the newly committed zero-offset rule may include its
                // exact anchor. Other rules keep their strict future window.
                var start = immediate ? shift.start.addingTimeInterval(-1) : window.start
                while start < window.end, accepted < limit {
                    let count = limit - accepted
                    let batch = try WorkspaceReminder.project(rule, shift: shift, now: start,
                                                              until: window.end, capacity: count)
                    warnings += batch.warnings.map { .work(profile: shift.profile, origin: origin, rule: rule.id, $0) }
                    for row in batch.requests { _ = try submit(row) }
                    guard batch.requests.count == count, let next = batch.requests.last?.fire, next > start else { break }
                    start = next
                }
            }
        }
    }
}
