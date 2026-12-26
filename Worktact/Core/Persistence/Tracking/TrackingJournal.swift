import Foundation
import GRDB

enum TrackingJournal {
    static func insert(_ entry: TrackingEvent, in db: Database) throws {
        try entry.validate()
        try TrackingBudget.reserve(.event(entry), in: db)
        try db.execute(sql: """
            INSERT INTO trackingEvent(id,profile,category,target,reason,changed,revision) VALUES(?,?,?,?,?,?,?)
            """, arguments: [entry.id,entry.profile,entry.category.rawValue,entry.target,
                             entry.reason.rawValue,entry.changed.timeIntervalSinceReferenceDate,entry.revision])
    }

    static func decode(_ row: Row) throws -> TrackingEvent {
        let category: String = try row.decode(forColumn: "category")
        let reason: String = try row.decode(forColumn: "reason")
        guard let kind = TrackingEvent.Category(rawValue: category),
              let action = TrackingEvent.Reason(rawValue: reason) else { throw StoreFailure.damaged }
        let value = try TrackingEvent(id: row.decode(forColumn: "id"), profile: row.decode(forColumn: "profile"),
                                      category: kind, target: row.decode(forColumn: "target"), reason: action,
                                      changed: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "changed")),
                                      revision: row.decode(forColumn: "revision"))
        try value.validate()
        return value
    }

    static func prior(_ id: UUID, in db: Database) throws -> TrackingEvent? {
        try Row.fetchOne(db, sql: "SELECT * FROM trackingEvent WHERE id=?", arguments: [id]).map(decode)
    }

    static func record(_ shift: ActualShift, eventID: UUID = UUID(), in db: Database) throws {
        let reason = shift.change == .created ? shift.source.rawValue : shift.change.rawValue
        guard let action = TrackingEvent.Reason(rawValue: reason) else { throw StoreFailure.invalid }
        try ShiftDatabase.write(shift, in: db)
        try insert(TrackingEvent(id: eventID, profile: shift.profile, category: .actual,
                                 target: shift.id.uuidString, reason: action,
                                 changed: shift.modified, revision: shift.revision), in: db)
    }
}

/// A single page of missed starts plus all open shifts. The cursor is saved in
/// the same transaction as the work and its audit. Repeat until caught up.
struct ReplayPage: Sendable {
    let changes: Int
    let hasMore: Bool
}

enum TrackingReplay {
    static func attendance(_ policy: TrackingPolicy, in span: WorkInterval, db: Database) throws -> Attendance {
        let window = try ScheduleDatabase.resolver(policy, range: span, in: db).resolve(in: span)
        let active = try ShiftDatabase.open(profile: policy.profile, in: db)
        var rows = Dictionary(uniqueKeysWithValues: active.map { ($0.id,$0) })
        for planned in window.periods {
            if let stored = try ShiftDatabase.linked(planned.id, in: db) { rows[stored.id] = stored }
        }
        return Attendance(profile: policy.profile, plan: window, existing: Array(rows.values), policy: policy.breaks)
    }

    static func reconcile(_ profile: UUID, zone: String, enabled: Bool, now: Date, in db: Database) throws -> ReplayPage {
        var policy = try ScheduleDatabase.policy(profile, zone: zone, in: db)
        try policy.validate()
        guard now.timeIntervalSinceReferenceDate.isFinite,
              let tz = TimeZone(identifier: policy.zone) else { throw TrackingError.invalid }
        if !enabled, policy.consent != nil {
            try policy.setConsent(firstStart: nil, now: now)
            policy.revision += 1
            try ScheduleDatabase.save(policy, in: db)
            try TrackingJournal.insert(TrackingEvent(id: UUID(), profile: profile, category: .policy,
                                                     target: profile.uuidString, reason: .disable,
                                                     changed: now, revision: policy.revision), in: db)
        }
        let from = policy.checkedThrough ?? policy.consent?.firstStart
        let calendar = WorkCalendar(timeZone: tz)
        var changes: [ActualShift]
        var more = false
        if enabled, let consent = policy.consent, let from, from <= now,
           let day = calendar.localDay(containing: from) {
            let limit = try calendar.span(starting: day, days: 28).end
            let until = min(limit, Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.nextUp))
            guard let range = WorkInterval(start: from, end: until) else { throw TrackingError.invalidWindow }
            let input = try attendance(policy, in: range, db: db)
            // A continuation that started before this cursor is never a new start.
            let starts = PlanWindow(periods: input.plan.periods.filter { range.contains($0.span.start) },
                                    absences: input.plan.absences, warnings: input.plan.warnings)
            let page = Attendance(profile: profile, plan: starts, existing: input.existing, policy: policy.breaks)
            changes = try page.changes(consent: consent, now: now)
            more = until <= now
            // Record even an empty page. Adding a past plan later must not
            // silently import work on a day that has already been reviewed.
            policy.checkedThrough = until
            if !changes.isEmpty {
                policy.revision += 1
                try ScheduleDatabase.save(policy, in: db)
            } else {
                let data = try JSONEncoder().encode(policy)
                try db.execute(sql: "UPDATE trackingPolicy SET payload=? WHERE profile=? AND revision=?",
                               arguments: [data,profile,policy.revision])
            }
        } else {
            let active = try ShiftDatabase.open(profile: profile, in: db)
            let empty = PlanWindow(periods: [], absences: [:], warnings: [])
            changes = try Attendance(profile: profile, plan: empty, existing: active, policy: policy.breaks)
                .changes(consent: nil, now: now)
        }
        for item in changes { try TrackingJournal.record(item, in: db) }
        return ReplayPage(changes: changes.count, hasMore: more)
    }
}
