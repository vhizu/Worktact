import Foundation

enum TrackingError: Error, Equatable {
    case invalid, duplicate, wrongProfile, stale, inactive, notFinished, invalidWindow, outdatedPreview
}

/// A value copy is changed before the transaction commits its new revision and audit event.
/// The initial plan and the break rules are immutable snapshots.
struct ActualShift: Identifiable, Equatable, Codable, Sendable {
    enum Source: String, Codable, Sendable { case automatic, confirmedHistory, manual }
    enum Change: String, Codable, Sendable {
        case created, automaticEnd, manualEnd, adjustedStart, adjustedEnd, correction, skipped, rest
    }
    enum Phase: Codable, Equatable, Sendable {
        case working(start: Date, deadline: Date?)
        case finished(WorkInterval)
        case skipped

        var start: Date? {
            switch self {
            case .working(let start, _): start
            case .finished(let span): span.start
            case .skipped: nil
            }
        }
    }

    let id: UUID
    let profile: UUID
    let zone: String
    let planned: PlannedPeriod?
    let source: Source
    let created: Date
    private(set) var phase: Phase
    private(set) var rest: BreakLedger
    private(set) var revision: Int
    private(set) var modified: Date
    private(set) var change: Change

    init(id: UUID, profile: UUID, zone: String, planned: PlannedPeriod?, source: Source,
         phase: Phase, policy: BreakPolicy, now: Date) throws {
        self.id = id
        self.profile = profile
        self.zone = zone
        self.planned = planned
        self.source = source
        self.phase = phase
        self.created = now
        modified = now
        change = phase == .skipped ? .skipped : .created
        revision = 1
        rest = try BreakLedger(policy: policy)
        try validate()
    }

    func validate() throws {
        guard revision > 0, revision < Int.max, created <= modified, created.timeIntervalSinceReferenceDate.isFinite,
              modified.timeIntervalSinceReferenceDate.isFinite, TimeZone.supportsWorkIdentifier(zone),
              source == .manual || planned != nil else { throw TrackingError.invalid }
        if let planned {
            guard planned.id.profile == profile, planned.zone == zone else { throw TrackingError.wrongProfile }
        }
        try rest.policy.validate()
        switch phase {
        case let .working(start, deadline):
            guard source == .manual || deadline != nil else { throw TrackingError.invalid }
            if let deadline {
                guard deadline.timeIntervalSinceReferenceDate.isFinite,
                      deadline > modified else { throw TrackingError.invalid }
            }
            _ = try rest.summary(in: RestBounds(start: start, end: nil, now: modified))
        case let .finished(span):
            _ = try rest.summary(in: RestBounds(start: span.start, end: span.end, now: modified))
        case .skipped:
            guard planned != nil, rest.sessions.isEmpty else { throw TrackingError.invalid }
        }
    }

    /// Persist the immutable policy with the shift. Sessions live in their
    /// own table and must be checked against the original recorded bounds.
    func header() throws -> ActualShift {
        try validate()
        var result = self
        result.rest = try BreakLedger(policy: rest.policy)
        return result
    }

    func attaching(_ sessions: [BreakSession]) throws -> ActualShift {
        guard rest.sessions.isEmpty else { throw TrackingError.duplicate }
        try validate()
        if sessions.isEmpty { return self }
        var result = self
        result.rest = try BreakLedger(policy: rest.policy, sessions: sessions, in: bounds(at: modified))
        try result.validate()
        return result
    }

    func bounds(at now: Date) throws -> RestBounds {
        switch phase {
        case let .working(start, deadline):
            let cutoff = deadline.flatMap { $0 <= now ? $0 : nil }
            return RestBounds(start: start, end: cutoff, now: now)
        case let .finished(span): return RestBounds(start: span.start, end: span.end, now: now)
        case .skipped: throw TrackingError.inactive
        }
    }

    /// A backwards clock must never turn an event into negative elapsed time.
    func elapsed(at now: Date) -> WorkInterval? {
        guard let bounds = try? bounds(at: now) else { return nil }
        return WorkInterval(start: bounds.start, end: bounds.end ?? now)
    }

    private mutating func update(_ reason: Change, phase: Phase, rest: BreakLedger,
                                 revision expected: Int, now: Date) throws {
        guard revision == expected, revision < Int.max else { throw TrackingError.stale }
        guard now >= modified else { throw TrackingError.invalid }
        var draft = self
        draft.phase = phase
        draft.rest = rest
        draft.modified = now
        draft.change = reason
        draft.revision += 1
        try draft.validate()
        self = draft
    }

    mutating func reconcile(at now: Date) throws {
        guard case let .working(start, deadline?) = phase, deadline <= now else { return }
        guard let span = WorkInterval(start: start, end: deadline) else { throw TrackingError.invalid }
        try update(.automaticEnd, phase: .finished(span), rest: rest, revision: revision, now: now)
    }

    mutating func finish(at end: Date, revision: Int, now: Date) throws {
        guard case let .working(start, deadline) = phase,
              deadline.map({ now < $0 }) ?? true else { throw TrackingError.inactive }
        guard let span = WorkInterval(start: start, end: end) else { throw TrackingError.invalid }
        try update(.manualEnd, phase: .finished(span), rest: rest, revision: revision, now: now)
    }

    mutating func rescheduleEnd(_ newEnd: Date, revision: Int, now: Date) throws {
        guard case let .working(start, deadline) = phase, deadline.map({ $0 > now }) ?? true else {
            throw TrackingError.inactive
        }
        try update(.adjustedEnd, phase: .working(start: start, deadline: newEnd),
                   rest: rest, revision: revision, now: now)
    }

    mutating func correctStart(_ start: Date, revision: Int, now: Date) throws {
        guard case let .working(_, deadline) = phase else { throw TrackingError.inactive }
        try update(.adjustedStart, phase: .working(start: start, deadline: deadline),
                   rest: rest, revision: revision, now: now)
    }

    mutating func correct(to span: WorkInterval, revision: Int, now: Date) throws {
        guard case .finished = phase else { throw TrackingError.notFinished }
        try update(.correction, phase: .finished(span), rest: rest, revision: revision, now: now)
    }

    mutating func skip(revision: Int, now: Date) throws {
        guard planned != nil, phase != .skipped else { throw TrackingError.inactive }
        // Marking a closed planned shift absent is an explicit correction.
        // Never discard recorded breaks, even for an automatically closed shift.
        guard rest.sessions.isEmpty else { throw TrackingError.invalid }
        try update(.skipped, phase: .skipped, rest: rest, revision: revision, now: now)
    }

    mutating func editRest(revision: Int, now: Date, edit: (inout BreakLedger, RestBounds) throws -> Void) throws {
        var next = rest
        try edit(&next, bounds(at: now))
        guard next.policy == rest.policy else { throw TrackingError.invalid }
        try update(.rest, phase: phase, rest: next, revision: revision, now: now)
    }
}
