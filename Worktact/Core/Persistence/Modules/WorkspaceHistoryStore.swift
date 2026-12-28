import Foundation
import GRDB

extension LocalRepository: WorkspaceHistory {
    private func history<T>(_ owner: UUID, generation: Int, read: (WorkspaceLedger) throws -> T) throws -> T {
        try Task.checkCancellation()
        return try access().read { db in
            let state = try FoundationDatabase.read(db)
            guard state.preferences.modules.contains(.workspace) else { throw TrackingIssue.disabled }
            guard state.profiles.contains(where: { $0.id == owner }) else { throw TrackingIssue.inactiveProfile }
            guard generation == state.revision else { throw JournalIssue.stale }
            return try read(WorkspaceLedger(db: db))
        }
    }

    func shiftPage(_ owner: UUID, generation: Int,
                   after cursor: WorkspaceHistoryPosition?) throws -> WorkspaceHistoryPage<WorkspaceShift> {
        try history(owner, generation: generation) {
            try $0.shiftPage(owner, generation: generation, after: cursor)
        }
    }

    func filterShiftPage(_ owner: UUID, generation: Int,
                         after cursor: WorkspaceHistoryPosition?) throws -> WorkspaceHistoryPage<WorkspaceShift> {
        try history(owner, generation: generation) {
            try $0.shiftPage(owner, generation: generation, after: cursor, filtering: true)
        }
    }

    func shiftChoice(_ owner: UUID, generation: Int, id: UUID) throws -> WorkspaceShift {
        try history(owner, generation: generation) { try $0.choice(owner, id: id) }
    }

    func runPage(_ owner: UUID, generation: Int, group: WorkspaceRunGroup,
                 after cursor: WorkspaceHistoryPosition?) throws -> WorkspaceHistoryPage<ChecklistRun> {
        try history(owner, generation: generation) {
            try $0.runPage(owner, generation: generation, group: group, after: cursor)
        }
    }
}

extension WorkspaceLedger {
    private static let window = 32

    func choice(_ owner: UUID, id: UUID) throws -> WorkspaceShift {
        guard let row = try ShiftDatabase.fetch(id, in: db), row.profile == owner else { throw JournalIssue.missingLink }
        return try choice(row)
    }

    func choice(_ row: ActualShift) throws -> WorkspaceShift {
        let start: Date
        let end: Date?
        switch row.phase {
        case .working(let began, let deadline): start = began; end = deadline
        case .finished(let span): start = span.start; end = span.end
        case .skipped: start = row.planned?.span.start ?? row.created; end = row.planned?.span.end
        }
        let format = Date.FormatStyle(date: .abbreviated, time: .standard, timeZone: TimeZone(identifier: row.zone) ?? .gmt)
        let planned = row.planned?.title.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        let interval = start.formatted(format) + " – " + (end?.formatted(format) ?? "…")
        let label = [planned, interval, row.zone, "#" + (try suffix(row))].filter { !$0.isEmpty }.joined(separator: " · ")
        if row.phase == .skipped {
            let prefix = NSLocalizedString("Пропуск", comment: "")
            return WorkspaceShift(id: row.id, profile: row.profile, title: prefix + " · " + label, skipped: true)
        }
        return WorkspaceShift(id: row.id, profile: row.profile, title: label)
    }

    /// Equal local times (including a DST fold) are common. Use a short reference
    /// and expand it on a collision even if the other shift is on a different page.
    private func suffix(_ row: ActualShift) throws -> String {
        let bytes = withUnsafeBytes(of: row.id.uuid) { Data($0) }
        let hex = row.id.uuidString.replacingOccurrences(of: "-", with: "")
        for width in 3..<16 {
            let prefix = bytes.prefix(width)
            let lower = Data(prefix) + Data(repeating: 0, count: 16 - width)
            let upper = Data(prefix) + Data(repeating: 255, count: 16 - width)
            let other = try Int.fetchOne(db, sql: """
                SELECT 1 FROM actualShift WHERE profile=? AND id BETWEEN ? AND ? AND id<>? LIMIT 1
                """, arguments: [row.profile, lower, upper, row.id])
            if other == nil { return String(hex.prefix(width * 2)) }
        }
        return hex
    }

    func shiftPage(_ owner: UUID, generation: Int,
                   after cursor: WorkspaceHistoryPosition?, filtering: Bool = false) throws -> WorkspaceHistoryPage<WorkspaceShift> {
        // Preserve the original fact link after a skip. Only the history
        // filter can see such rows, and only while a live record uses them.
        let scope = """
            SELECT id,begin FROM actualShift WHERE profile=? AND status IN ('working','finished')
            """
        let skips = """
            UNION ALL SELECT a.id,a.plannedStart AS begin FROM actualShift AS a
            WHERE a.profile=? AND a.status='skipped' AND EXISTS (
                SELECT 1 FROM workspaceHead AS h WHERE h.profile=a.profile AND h.kind='record'
                AND h.shift=a.id AND h.archived=0
            )
            """
        let order = "ORDER BY begin DESC,id DESC LIMIT ?"
        let results: [Row]
        if let cursor {
            guard cursor.profile == owner, cursor.generation == generation else { throw JournalIssue.stale }
            switch (filtering, cursor.boundary) {
            case (false, .shift(let start, let id)):
                results = try Row.fetchAll(db, sql: "\(scope) AND (begin,id)<(?,?) \(order)",
                                           arguments: [owner, start.timeIntervalSinceReferenceDate, id, Self.window + 1])
            case (true, .filterShift(let start, let id)):
                let tick = start.timeIntervalSinceReferenceDate
                results = try Row.fetchAll(db, sql: """
                    \(scope) AND (begin,id)<(?,?)
                    \(skips) AND (a.plannedStart,a.id)<(?,?) \(order)
                    """, arguments: [owner, tick, id, owner, tick, id, Self.window + 1])
            default: throw JournalIssue.stale
            }
        } else if filtering {
            results = try Row.fetchAll(db, sql: "\(scope) \(skips) \(order)", arguments: [owner, owner, Self.window + 1])
        } else {
            results = try Row.fetchAll(db, sql: "\(scope) \(order)", arguments: [owner, Self.window + 1])
        }
        var rows = [WorkspaceShift]()
        var last: WorkspaceHistoryPosition?
        for item in results.prefix(Self.window) {
            try Task.checkCancellation()
            let id: UUID = try item.decode(forColumn: "id")
            let date = Date(timeIntervalSinceReferenceDate: try item.decode(forColumn: "begin"))
            rows.append(try choice(owner, id: id))
            let boundary: WorkspaceHistoryPosition.Boundary = filtering ? .filterShift(start: date, id: id) : .shift(start: date, id: id)
            last = WorkspaceHistoryPosition(profile: owner, generation: generation, boundary: boundary)
        }
        return WorkspaceHistoryPage(profile: owner, generation: generation, rows: rows,
                                    next: results.count > rows.count ? last : nil)
    }

    private struct RunHead {
        let date: Double
        let key: String
        let completed: Bool
        let size: Int
    }

    /// Seek each status through workspace_page, then merge at most two bounded
    /// result sets. A combined unindexed sort would visit every year of history.
    func runPage(_ owner: UUID, generation: Int, group: WorkspaceRunGroup,
                 after cursor: WorkspaceHistoryPosition?) throws -> WorkspaceHistoryPage<ChecklistRun> {
        let scope = """
            SELECT occurred,target,(SELECT length(payload) FROM workspaceRevision WHERE id=event) AS bytes
            FROM workspaceHead WHERE profile=? AND kind='run' AND archived=?
            """
        let order = "ORDER BY occurred DESC,target DESC LIMIT ?"
        var heads = [RunHead]()
        for completed in [false, true] {
            if group == .completed && !completed || group == .active && completed { continue }
            let fetched: [Row]
            if let cursor {
                guard cursor.profile == owner, cursor.generation == generation,
                      case .run(let source, let stamp, let key) = cursor.boundary, source == group
                else { throw JournalIssue.stale }
                fetched = try Row.fetchAll(db, sql: "\(scope) AND (occurred,target)<(?,?) \(order)",
                                           arguments: [owner, completed, stamp.timeIntervalSinceReferenceDate, key, Self.window + 1])
            } else {
                fetched = try Row.fetchAll(db, sql: "\(scope) \(order)", arguments: [owner, completed, Self.window + 1])
            }
            for row in fetched {
                heads.append(try RunHead(date: row.decode(forColumn: "occurred"), key: row.decode(forColumn: "target"),
                                         completed: completed, size: row.decode(forColumn: "bytes")))
            }
        }
        heads.sort { ($0.date, $0.key) > ($1.date, $1.key) }
        var rows = [ChecklistRun]()
        var bytes = 0
        for item in heads.prefix(Self.window) {
            try Task.checkCancellation()
            guard (1...ArchiveFrames.frameLimit).contains(item.size) else { throw StoreFailure.damaged }
            if !rows.isEmpty && bytes + item.size > 2 * 1_024 * 1_024 { break }
            guard case .run(let run)? = try head(profile: owner, kind: "run", target: item.key),
                  run.version.profile == owner, run.created.timeIntervalSinceReferenceDate == item.date,
                  run.completed == item.completed else { throw StoreFailure.damaged }
            rows.append(run)
            bytes += item.size
        }
        var next: WorkspaceHistoryPosition?
        if rows.count < heads.count, let last = rows.last {
            next = WorkspaceHistoryPosition(profile: owner, generation: generation,
                                            boundary: .run(group, created: last.created, target: last.id.storageKey))
        }
        return WorkspaceHistoryPage(profile: owner, generation: generation, rows: rows, next: next)
    }
}
