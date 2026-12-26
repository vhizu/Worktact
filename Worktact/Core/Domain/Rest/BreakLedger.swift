import Foundation

struct BreakSession: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let kindID: UUID
    let start: Date
    let end: Date?
}

struct RestSummary: Equatable, Sendable {
    /// Unresolved sessions are never charged as known time.
    let countedSeconds: TimeInterval
    let allSeconds: TimeInterval
    let unpaid: IntervalSet
    let limitSeconds: Int?
    let active: BreakSession?
    let needsCorrection: BreakSession?

    var remainingSeconds: TimeInterval? { limitSeconds.map { TimeInterval($0) - countedSeconds } }
}

struct RestBounds: Sendable {
    let start: Date
    let end: Date?
    let now: Date

    func validate() throws {
        guard start.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              start <= now else { throw RestError.invalidTime }
        if let end {
            guard start < end, end <= now else { throw RestError.invalidTime }
        }
    }
}

/// A ledger is embedded in exactly one actual shift. Callers commit the edited
/// copy, shift revision and audit event together. No mutation during preview.
struct BreakLedger: Codable, Equatable, Sendable {
    let policy: BreakPolicy
    private(set) var sessions: [BreakSession]

    init(policy: BreakPolicy) throws {
        try policy.validate()
        self.policy = policy
        sessions = []
    }

    init(policy: BreakPolicy, sessions: [BreakSession], in bounds: RestBounds) throws {
        self.policy = policy
        self.sessions = sessions
        _ = try summary(in: bounds)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        policy = try c.decode(BreakPolicy.self, forKey: .policy)
        sessions = try c.decode([BreakSession].self, forKey: .sessions)
        try policy.validate()
        // Reject impossible internal histories before any edit can target an ID.
        // The owning shift must additionally validate its actual bounds on import.
        guard Set(sessions.map(\.id)).count == sessions.count else { throw RestError.duplicate }
        if let first = sessions.first, let last = sessions.last {
            let extent = RestBounds(start: first.start, end: nil, now: last.end ?? last.start)
            _ = try summary(in: extent)
        }
    }

    func summary(in bounds: RestBounds) throws -> RestSummary {
        try policy.validate()
        try bounds.validate()
        let kinds = Dictionary(uniqueKeysWithValues: policy.kinds.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var previousEnd = bounds.start
        var total: TimeInterval = 0
        var counted: TimeInterval = 0
        var unpaid: [WorkInterval] = []
        var pending: BreakSession?
        for item in sessions {
            guard let kind = kinds[item.kindID] else { throw RestError.unknownKind }
            guard seen.insert(item.id).inserted else { throw RestError.duplicate }
            guard item.start >= bounds.start, item.start <= bounds.now,
                  bounds.end.map({ item.start < $0 }) ?? true else { throw RestError.outsideShift }
            guard item.start >= previousEnd, pending == nil else { throw RestError.overlap }
            if let end = item.end {
                guard end > item.start else { throw RestError.invalidTime }
                guard end <= (bounds.end ?? bounds.now) else { throw RestError.outsideShift }
                previousEnd = end
            } else {
                pending = item
                if bounds.end != nil { continue }
            }
            let cutoff = item.end ?? bounds.now
            if item.start == cutoff { continue }
            guard let span = WorkInterval(start: item.start, end: cutoff) else { throw RestError.invalidTime }
            total += span.seconds
            if kind.countsTowardLimit { counted += span.seconds }
            if !kind.paid { unpaid.append(span) }
        }
        return RestSummary(countedSeconds: counted, allSeconds: total, unpaid: IntervalSet(unpaid),
                           limitSeconds: policy.limitSeconds, active: bounds.end == nil ? pending : nil,
                           needsCorrection: bounds.end == nil ? nil : pending)
    }

    private mutating func replace(_ updated: [BreakSession], in bounds: RestBounds) throws {
        var draft = self
        draft.sessions = updated.sorted { $0.start < $1.start }
        _ = try draft.summary(in: bounds)
        self = draft
    }

    mutating func start(id: UUID, kind: UUID, in bounds: RestBounds) throws {
        guard bounds.end == nil else { throw RestError.shiftClosed }
        guard !sessions.contains(where: { $0.end == nil }) else { throw RestError.alreadyActive }
        let item = BreakSession(id: id, kindID: kind, start: bounds.now, end: nil)
        try replace(sessions + [item], in: bounds)
    }

    mutating func finish(_ id: UUID, in bounds: RestBounds) throws {
        guard bounds.end == nil else { throw RestError.shiftClosed }
        guard let active = sessions.first(where: { $0.id == id && $0.end == nil }) else { throw RestError.notActive }
        let span = WorkInterval(start: active.start, end: bounds.now)
        guard let span else { throw RestError.invalidTime }
        try correct(id, kind: active.kindID, span: span, in: bounds)
    }

    mutating func add(id: UUID, kind: UUID, span: WorkInterval, in bounds: RestBounds) throws {
        let item = BreakSession(id: id, kindID: kind, start: span.start, end: span.end)
        try replace(sessions + [item], in: bounds)
    }

    mutating func correct(_ id: UUID, kind: UUID, span: WorkInterval, in bounds: RestBounds) throws {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { throw RestError.unknownSession }
        var next = sessions
        next[index] = BreakSession(id: id, kindID: kind, start: span.start, end: span.end)
        try replace(next, in: bounds)
    }

    mutating func remove(_ id: UUID, in bounds: RestBounds) throws {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { throw RestError.unknownSession }
        var next = sessions
        next.remove(at: index)
        try replace(next, in: bounds)
    }
}
