import Foundation
import GRDB

/// Run inside one writer transaction with the current active profiles and a
/// single clock reading. Return false when the command was previously committed.
struct TrackingWriter {
    let profiles: [UUID: String]
    let scheduleEnabled: Bool
    let now: Date
    let db: Database

    func perform(_ command: TrackingCommand) throws -> Bool {
        let profile = command.profile
        guard let zone = profiles[profile] else { throw TrackingIssue.inactiveProfile }
        if let prior = try TrackingJournal.prior(command.id, in: db) {
            guard prior.profile == profile else { throw TrackingError.wrongProfile }
            return false
        }
        var policy = try ScheduleDatabase.policy(profile, zone: zone, in: db)
        guard policy.revision == command.policyRevision else { throw StoreFailure.stale }

        func record(_ shift: ActualShift, checkOverlap: Bool) throws {
            if checkOverlap, !command.conflictsAccepted, try overlaps(shift) {
                throw TrackingIssue.conflict
            }
            try TrackingJournal.record(shift, eventID: command.id, in: db)
        }
        let category: TrackingEvent.Category
        let reason: TrackingEvent.Reason
        var target = profile.uuidString
        switch command.operation {
        case let .settings(rules, options):
            guard !rules.kinds.isEmpty else { throw RestError.invalidRule }
            policy.breaks = rules
            policy.reminders = options
            category = .policy
            reason = .configure
        case let .enable(firstStart, history):
            guard scheduleEnabled else { throw TrackingIssue.disabled }
            guard policy.consent == nil else { throw StoreFailure.stale }
            if let history {
                for page in try history.pages(for: profile, now: now) {
                    try Task.checkCancellation()
                    let input = try TrackingReplay.attendance(policy, in: page.preview.starts, db: db)
                    let confirmed = try input.confirm(page.preview, choices: page.choices, now: now)
                    for item in confirmed {
                        if !command.conflictsAccepted, try overlaps(item) { throw TrackingIssue.conflict }
                        try TrackingJournal.record(item, in: db)
                    }
                }
            }
            try policy.setConsent(firstStart: firstStart ?? now, now: now)
            category = .policy
            reason = .enable
        case .disable:
            try policy.setConsent(firstStart: nil, now: now)
            category = .policy
            reason = .disable
        case let .schedule(edit, types):
            guard scheduleEnabled else { throw TrackingIssue.disabled }
            let proposal = try propose(edit, policy: policy)
            if !proposal.conflicts.isEmpty && !command.conflictsAccepted { throw TrackingIssue.conflict }
            if !proposal.unresolved.isEmpty && !command.conflictsAccepted { throw TrackingIssue.unresolved }
            guard let tz = TimeZone(identifier: policy.zone),
                  let today = WorkCalendar(timeZone: tz).localDay(containing: now) else { throw PlanError.unknownZone }
            for type in types {
                try ScheduleDatabase.insert(ShiftTypeRecord(profile: profile, snapshot: type,
                                                            created: now, current: true), in: db)
            }
            let version: PlanVersion?
            category = .rule
            switch edit {
            case .insert(let added):
                version = added
                reason = .insert
            case let .revise(id, replacement):
                try ScheduleDatabase.cancel(id, profile: profile, at: now, today: today, in: db)
                version = replacement
                reason = .revise
            case .cancel(let id):
                try ScheduleDatabase.cancel(id, profile: profile, at: now, today: today, in: db)
                version = nil
                target = id.uuidString
                reason = .cancel
            }
            if let version {
                target = version.id.uuidString
                try ScheduleDatabase.insert(RuleRecord(profile: profile, version: version,
                                                       created: now, cancelled: nil), in: db)
            }
        case .exception(let change):
            guard scheduleEnabled else { throw TrackingIssue.disabled }
            try changeException(change, retiring: false, policy: policy, accepted: command.conflictsAccepted)
            target = change.id.storageKey
            category = .exception
            reason = .revise
        case .clear(let key):
            guard scheduleEnabled else { throw TrackingIssue.disabled }
            guard let prior = try ScheduleDatabase.exception(key, in: db), !prior.retired else {
                throw TrackingIssue.unknownTarget
            }
            try changeException(prior.change, retiring: true, policy: policy, accepted: command.conflictsAccepted)
            target = key.storageKey
            category = .exception
            reason = .clear
        case let .start(plan, start, until):
            if let plan { try check(plan, policy: policy) }
            let phase = ActualShift.Phase.working(start: start ?? now, deadline: until ?? plan?.span.end)
            let shift = try ActualShift(id: UUID(), profile: profile, zone: policy.zone, planned: plan,
                                        source: .manual, phase: phase, policy: policy.breaks, now: now)
            try record(shift, checkOverlap: true)
            return true
        case .add(let span):
            let shift = try ActualShift(id: UUID(), profile: profile, zone: policy.zone, planned: nil,
                                        source: .manual, phase: .finished(span), policy: policy.breaks, now: now)
            try record(shift, checkOverlap: true)
            return true
        case .skip(let plan):
            try check(plan, policy: policy)
            let shift = try ActualShift(id: UUID(), profile: profile, zone: policy.zone, planned: plan,
                                        source: .manual, phase: .skipped, policy: policy.breaks, now: now)
            try record(shift, checkOverlap: false)
            return true
        case let .edit(key, action):
            guard key.profile == profile, var current = try ShiftDatabase.fetch(key.id, in: db) else {
                throw TrackingIssue.unknownTarget
            }
            try action.apply(to: &current, target: key, now: now)
            switch action {
            case .extend, .startAt, .correct: try record(current, checkOverlap: true)
            default: try record(current, checkOverlap: false)
            }
            return true
        }
        policy.revision += 1
        try ScheduleDatabase.save(policy, in: db)
        try TrackingJournal.insert(TrackingEvent(id: command.id, profile: profile, category: category,
                                                 target: target, reason: reason, changed: now,
                                                 revision: policy.revision), in: db)
        return true
    }

    private func check(_ plan: PlannedPeriod, policy: TrackingPolicy) throws {
        guard scheduleEnabled else { throw TrackingIssue.disabled }
        guard plan.id.profile == policy.profile else { throw TrackingError.wrongProfile }
        let resolver = try ScheduleDatabase.resolver(policy, range: plan.span, in: db)
        guard try resolver.resolve(in: plan.span).periods.contains(plan),
              try ShiftDatabase.linked(plan.id, in: db) == nil else { throw StoreFailure.stale }
    }

    private func overlaps(_ shift: ActualShift) throws -> Bool {
        guard let start = shift.phase.start else { return false }
        let limit: Date
        switch shift.phase {
        case .working(_, let deadline):
            limit = deadline ?? Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.nextUp)
        case .finished(let span): limit = span.end
        case .skipped: return false
        }
        guard let range = WorkInterval(start: start, end: limit) else { throw TrackingError.invalidWindow }
        for (profile,zone) in profiles {
            let others = try ShiftDatabase.history(profile: profile, range: range, in: db)
            if others.contains(where: { $0.id != shift.id && $0.phase != .skipped }) { return true }
            if scheduleEnabled {
                let policy = try ScheduleDatabase.policy(profile, zone: zone, in: db)
                let plans = try ScheduleDatabase.resolver(policy, range: range, in: db).resolve(in: range)
                for item in plans.periods where item.id != shift.planned?.id {
                    if try ShiftDatabase.linked(item.id, in: db) == nil { return true }
                }
            }
        }
        return false
    }
}
