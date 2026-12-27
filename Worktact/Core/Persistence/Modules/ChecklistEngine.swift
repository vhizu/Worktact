import Foundation
import GRDB

/// Run in a single writer transaction after tracking reconciliation. The caller
/// owns the FoundationState revision and must roll back the transaction on error.
struct ChecklistEngine {
    let db: Database
    let now: Date

    struct Result: Sendable {
        var changed = false
        var next: Date?
        var clockWarning = false
        fileprivate var hasMore = false

        fileprivate mutating func resume(_ now: Date) {
            hasMore = true
            wake(at: now.addingTimeInterval(1))
        }

        fileprivate mutating func wake(at date: Date) {
            next = min(next ?? date, date)
        }
    }

    private struct Pass {
        var result = Result()
        var writes = 12
        var slots = 192
        var prepared = false
    }

    /// A publication changes the lower time boundary for new starts. Complete
    /// pending work for this template under its original version in the same
    /// transaction. Cancelling or exhausting the backup budget rolls both back.
    func finishPublication(_ state: FoundationState, owner: UUID, template: UUID) throws {
        while try reconcile(state, only: (owner, template)).hasMore {
            try Task.checkCancellation()
        }
    }

    func reconcile(_ state: FoundationState, only scope: (owner: UUID, template: UUID)? = nil) throws -> Result {
        guard state.preferences.modules.contains(.workspace) else { return Result() }
        guard WorkCalendar(timeZone: .gmt).localDay(containing: now) != nil else { throw StoreFailure.invalid }
        var pass = Pass()
        let ledger = WorkspaceLedger(db: db)
        let activation = try ProfileAvailability(archived: false, gaps: state.workspacePauses ?? [])
        for owner in state.profiles where !owner.archived {
            if let scope, scope.owner != owner.id { continue }
            let availability = try ProfileAvailability(archived: false, gaps: state.archiveGaps?[owner.id] ?? [])
            var after = ""
            while true {
                try Task.checkCancellation()
                let rows = try Row.fetchAll(db, sql: """
                    SELECT target, event, occurred FROM workspaceHead
                    WHERE profile=? AND kind='checklist' AND archived=0 AND target>?
                      AND (? IS NULL OR target=?)
                    ORDER BY target LIMIT 24
                    """, arguments: [owner.id, after, scope?.template.uuidString, scope?.template.uuidString])
                for row in rows {
                    try Task.checkCancellation()
                    after = try row.decode(forColumn: "target")
                    let stamp: Double = try row.decode(forColumn: "occurred")
                    let published = Date(timeIntervalSinceReferenceDate: stamp)
                    guard stamp.isFinite,
                          case .checklist(let template)? = try ledger.head(profile: owner.id, kind: "checklist", target: after),
                          !template.archived, template.id.uuidString == after, template.current.profile == owner.id
                    else { throw StoreFailure.damaged }
                    let schema = template.current.schema
                    if schema.atShiftStart {
                        try shifts(owner, template: template.id, since: published, pass: &pass)
                    }
                    if let schedule = schema.schedule {
                        if !pass.prepared {
                            try prepareCache()
                            pass.prepared = true
                        }
                        let event: UUID = try row.decode(forColumn: "event")
                        try scheduled(owner, template: template.id, since: published, event: event,
                                      schedule: schedule, availability: availability, activation: activation, pass: &pass)
                    }
                }
                if rows.count < 24 { break }
            }
        }
        return pass.result
    }

    /// Cross-source exclusion intentionally includes completed and prompted runs.
    /// A backdated correction or an automatic shift closed on restart can predate
    /// other already materialized shifts, so there is no "last shift" watermark.
    private func shifts(_ owner: WorkProfile, template: UUID, since published: Date, pass: inout Pass) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT a.id, a.begin FROM actualShift AS a
            WHERE a.profile=? AND a.status IN ('working','finished') AND a.begin>=?
              AND NOT EXISTS (
                SELECT 1 FROM profileArchiveGap AS g
                WHERE g.profile=a.profile AND (g.began IS NULL OR g.began<=a.begin)
                  AND (g.reopened IS NULL OR a.begin<g.reopened)
              )
              AND NOT EXISTS (
                SELECT 1 FROM workspacePause AS p
                WHERE (p.began IS NULL OR p.began<=a.begin) AND (p.reopened IS NULL OR a.begin<p.reopened)
              )
              AND NOT EXISTS (
                  SELECT 1 FROM workspaceHead AS h
                  WHERE h.profile=a.profile AND h.kind='run' AND h.shift=a.id AND h.template=?
              )
            ORDER BY a.begin, a.id LIMIT ?
            """, arguments: [owner.id, published.timeIntervalSinceReferenceDate, template.uuidString, pass.writes + 1])
        for row in rows {
            try Task.checkCancellation()
            let id: UUID = try row.decode(forColumn: "id")
            let start = Date(timeIntervalSinceReferenceDate: try row.decode(forColumn: "begin"))
            guard start <= now else {
                pass.result.wake(at: start)
                return
            }
            guard pass.writes > 0 else {
                pass.result.resume(now)
                return
            }
            try create(ChecklistKey(profile: owner.id, template: template, source: .shift(id)),
                       owner: owner, at: start, pass: &pass)
        }
    }

    /// Occurrence dates, not the app's relaunch time, are the run creation dates.
    private func create(_ key: ChecklistKey, owner: WorkProfile, at date: Date, pass: inout Pass) throws {
        let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db), profile: owner, now: date)
        let event = try writer.start(key) { id in
            guard let actual = try ShiftDatabase.fetch(id, in: db), actual.profile == owner.id,
                  actual.phase.start == date else { throw JournalIssue.missingLink }
            return WorkspaceShift(id: actual.id, profile: actual.profile, title: actual.id.uuidString)
        } reserve: { event in
            try TrackingBudget.reserve(.module(.workspace(event)), in: db)
        }
        if event != nil {
            pass.writes -= 1
            pass.result.changed = true
        }
    }

    /// The only durable evidence is a workspace head. Losing the TEMP table
    /// causes a bounded, idempotent rescan. Restore may reuse a publication UUID,
    /// so deleting a run or template head also invalidates its cached position.
    private func prepareCache() throws {
        try db.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS checklistScan (
                profile BLOB NOT NULL, target TEXT NOT NULL, publication BLOB NOT NULL,
                dayCode INTEGER NOT NULL, slotIndex INTEGER NOT NULL, wake REAL,
                PRIMARY KEY(profile,target)
            );
            CREATE TEMP TRIGGER IF NOT EXISTS invalidateChecklistScan
            AFTER DELETE ON main.workspaceHead WHEN OLD.kind IN ('run','checklist')
            BEGIN
                DELETE FROM checklistScan WHERE profile=OLD.profile AND
                    target=CASE WHEN OLD.kind='checklist' THEN OLD.target ELSE OLD.template END;
            END;
            """)
    }

    private func scheduled(_ owner: WorkProfile, template: UUID, since published: Date, event: UUID,
                           schedule: ChecklistSchedule, availability: ProfileAvailability,
                           activation: ProfileAvailability, pass: inout Pass) throws {
        let target = template.uuidString
        let cache = try Row.fetchOne(db, sql: """
            SELECT dayCode,slotIndex,wake FROM temp.checklistScan
            WHERE profile=? AND target=? AND publication=?
            """, arguments: [owner.id, target, event])
        if let cache, let wake: Double = try cache.decode(forColumn: "wake") {
            let next = Date(timeIntervalSinceReferenceDate: wake)
            if next > now {
                pass.result.wake(at: next)
                return
            }
        }
        let plan = try Plan(schedule, published: published)
        var day: LocalDay?
        var index = 0
        if let cache {
            let code: Int = try cache.decode(forColumn: "dayCode")
            guard code != 0 else { return }
            index = try cache.decode(forColumn: "slotIndex")
            day = LocalDay(year: code / 10_000, month: code / 100 % 100, day: code % 100)
            guard day != nil, plan.slots.indices.contains(index) else { throw StoreFailure.damaged }
        } else {
            day = try plan.firstDay()
        }
        var wake: Date?
        while let current = day {
            try Task.checkCancellation()
            guard pass.slots > 0 else {
                pass.result.resume(now)
                break
            }
            pass.slots -= 1
            let slot = plan.slots[index]
            if let stamp = try plan.resolve(slot.time, on: current, warning: &pass.result.clockWarning),
               stamp >= published, activation.active(at: stamp, fromLeft: false) == true,
               availability.active(at: stamp, fromLeft: false) == true {
                let key = ChecklistKey(profile: owner.id, template: template,
                                       source: .scheduled(slot: slot.id, day: current))
                let existing = try Int.fetchOne(db, sql: """
                    SELECT 1 FROM workspaceHead WHERE profile=? AND kind='run' AND target=?
                    """, arguments: [owner.id, key.storageKey])
                if existing == nil {
                    if stamp > now {
                        wake = stamp
                        pass.result.wake(at: stamp)
                        break
                    }
                    guard pass.writes > 0 else {
                        pass.result.resume(now)
                        break
                    }
                    try create(key, owner: owner, at: stamp, pass: &pass)
                }
            }
            index += 1
            if index == plan.slots.count {
                index = 0
                day = try plan.nextDay(after: current)
            }
        }
        let code = day.map { $0.year * 10_000 + $0.month * 100 + $0.day } ?? 0
        try db.execute(sql: """
            INSERT INTO temp.checklistScan(profile,target,publication,dayCode,slotIndex,wake) VALUES(?,?,?,?,?,?)
            ON CONFLICT(profile,target) DO UPDATE SET publication=excluded.publication,
                dayCode=excluded.dayCode,slotIndex=excluded.slotIndex,wake=excluded.wake
            """, arguments: [owner.id, target, event, code, index, wake?.timeIntervalSinceReferenceDate])
    }

    /// Jump directly between matching civil days, even for very sparse rules.
    /// A missing time has no occurrence. A repeated time uses its first instant.
    private struct Plan {
        let origin: LocalDay
        let publishedDay: LocalDay
        let publishedTime: WallTime
        let clock: WorkCalendar
        let rhythm: ChecklistSchedule.Rhythm
        let slots: [ChecklistSchedule.Slot]

        init(_ schedule: ChecklistSchedule, published: Date) throws {
            let calendar = try schedule.validate()
            guard let day = calendar.localDay(containing: published), let time = calendar.wallTime(at: published)
            else { throw StoreFailure.damaged }
            clock = calendar
            publishedDay = day
            publishedTime = time
            origin = schedule.first
            rhythm = schedule.rhythm
            slots = schedule.slots.sorted { Self.order($0.time) < Self.order($1.time) }
        }

        private static func order(_ time: WallTime) -> Int {
            time.hour * 3_600 + time.minute * 60 + time.second
        }

        func firstDay() throws -> LocalDay? {
            let start = max(origin, publishedDay)
            switch rhythm {
            case .every(let days):
                guard let distance = origin.distance(to: start), distance >= 0 else { throw ChecklistIssue.invalidSchedule }
                let remainder = distance % days
                return remainder == 0 ? start : start.adding(days: days - remainder)
            case .weekdays(let weekdays): return try matching(start, weekdays: weekdays)
            }
        }

        func nextDay(after day: LocalDay) throws -> LocalDay? {
            switch rhythm {
            case .every(let days): return day.adding(days: days)
            case .weekdays(let weekdays):
                guard let tomorrow = day.adding(days: 1) else { return nil }
                return try matching(tomorrow, weekdays: weekdays)
            }
        }

        private func matching(_ start: LocalDay, weekdays: [Int]) throws -> LocalDay? {
            guard let weekday = start.isoWeekday, let delta = weekdays.map({ ($0 - weekday + 7) % 7 }).min()
            else { throw ChecklistIssue.invalidSchedule }
            return start.adding(days: delta)
        }

        func resolve(_ time: WallTime, on day: LocalDay, warning: inout Bool) throws -> Date? {
            do {
                let value = try clock.resolve(time, on: day)
                if value.secondOccurrence != nil, day > publishedDay || Self.order(time) >= Self.order(publishedTime) {
                    warning = true
                }
                return value.date
            } catch WorkCalendar.ResolutionError.nonexistentTime, WorkCalendar.ResolutionError.nonexistentDay {
                if day > publishedDay || Self.order(time) >= Self.order(publishedTime) { warning = true }
                return nil
            }
        }
    }
}
