import Foundation

/// A frozen plan may refer to a type version absent from the local catalogue.
/// Never merge it with a namesake, an untyped extra or a catalogue ID.
enum PayShiftIdentity: Hashable, Sendable {
    case untyped, type(UUID), version(UUID)

    static func resolve(_ version: UUID?, types: [UUID: UUID]) -> Self {
        guard let version else { return .untyped }
        return types[version].map(Self.type) ?? .version(version)
    }
}

extension TrackingPage {
    /// Value this source at the same instant as this tracking snapshot.
    func earnings(profile: UUID) throws -> (PayWorkSource, [PayWorkSource.Origin: String]) {
        try earnings(profile: profile, coverage: IntervalSet([range]))
    }

    /// Civil periods may have disjoint coverage after a clock change. Only a
    /// pending break that could affect this coverage blocks its valuation.
    /// Keep the original work intervals for PayProjection to clip exactly once.
    func earnings(profile: UUID, coverage: IntervalSet, types: [UUID: UUID] = [:]) throws
        -> (PayWorkSource, [PayWorkSource.Origin: String]) {
        try Task.checkCancellation()
        guard asOf.timeIntervalSinceReferenceDate.isFinite, coverage.clipped(to: range) == coverage else {
            throw TrackingError.invalidWindow
        }
        var plans = [PayWorkSource.Plan]()
        var facts = [PayWorkSource.Fact]()
        var labels = [PayWorkSource.Origin: String]()
        var missing = Set<UUID>()
        var linked = Set<OccurrenceKey>()
        var shiftsSeen = Set<UUID>()
        var absent = Set(plan.absences.keys)
        for exception in exceptions where exception.id.profile == profile {
            if case .absence = exception.operation { absent.insert(exception.id) }
        }

        for item in plan.periods where item.id.profile == profile && !absent.contains(item.id) {
            try Task.checkCancellation()
            let link = item.id.storageKey
            guard labels.updateValue(item.title, forKey: .plan(link)) == nil else { throw TrackingError.duplicate }
            plans.append(.init(link: link, interval: item.span))
        }

        // Keep even facts moved outside this page. Their stable links still
        // displace the original planned occurrence in the forecast.
        for shift in shifts where shift.profile == profile {
            try Task.checkCancellation()
            guard shiftsSeen.insert(shift.id).inserted else { throw TrackingError.duplicate }
            try shift.validate()
            guard shift.modified <= asOf else { throw RestError.invalidTime }
            if let initial = shift.planned {
                guard linked.insert(initial.id).inserted else { throw TrackingError.duplicate }
                labels[.fact(shift.id)] = initial.title
            }
            let stage: PayWorkSource.Fact.Stage
            switch shift.phase {
            case .skipped:
                stage = .cancelled
            case .working, .finished:
                let bounds = try shift.bounds(at: asOf)
                let summary = try shift.rest.summary(in: bounds)
                if let pending = summary.needsCorrection, let end = bounds.end,
                   let uncertain = WorkInterval(start: pending.start, end: end), coverage.overlaps(uncertain) {
                    missing.insert(shift.id)
                }
                let breaks = try shift.rest.earningsBreaks(in: bounds)
                if let end = bounds.end {
                    // A reached deadline closes the elapsed interval even if
                    // reconciliation has not yet persisted the automatic end.
                    guard let span = WorkInterval(start: bounds.start, end: end) else { throw TrackingError.invalid }
                    stage = .closed(.init(interval: span, breaks: breaks))
                } else if case let .working(start, deadline) = shift.phase {
                    stage = .active(start: start, expectedEnd: deadline, breaks: breaks)
                } else { throw TrackingError.invalid }
            }
            facts.append(.init(id: shift.id, link: shift.planned?.id.storageKey, stage: stage,
                               shiftType: .resolve(shift.planned?.typeVersion, types: types)))
        }

        var result = PayWorkSource(profile: profile, plans: plans, facts: facts)
        result.pendingBreaks = missing
        return (result, labels)
    }
}

private extension BreakLedger {
    /// The owning shift already validated its immutable policy and sessions.
    /// A target duration or rest allowance never supplies an actual end time.
    func earningsBreaks(in bounds: RestBounds) throws -> [PayClock.Rest] {
        guard !sessions.isEmpty else { return [] }
        let modes = Dictionary(uniqueKeysWithValues: policy.kinds.map { ($0.id, $0.paid) })
        var result = [PayClock.Rest]()
        for session in sessions {
            try Task.checkCancellation()
            guard let paid = modes[session.kindID] else { throw RestError.unknownKind }
            if session.end == nil && bounds.end != nil { continue }
            let end = session.end ?? bounds.now
            if session.start == end { continue }
            guard let interval = WorkInterval(start: session.start, end: end) else { throw RestError.invalidTime }
            result.append(.init(interval: interval, paid: paid))
        }
        return result
    }
}
