import Foundation

struct HistorySelection: Sendable {
    let preview: HistoryPreview
    let choices: [OccurrenceKey: HistoryPreview.Choice]
}

enum ShiftEdit: Sendable {
    case finish
    case endAt(Date)
    case extend(Date)
    case startAt(Date)
    case correct(WorkInterval)
    case skip
    case startBreak(UUID)
    case finishBreak(UUID)
    case addBreak(UUID, WorkInterval)
    case editBreak(UUID, UUID, WorkInterval)
    case deleteBreak(UUID)

    func apply(to item: inout ActualShift, target: ShiftTarget, now: Date) throws {
        guard item.id == target.id, item.profile == target.profile, item.revision == target.revision else {
            throw TrackingError.stale
        }
        let revision = target.revision
        switch self {
        case .finish:
            try item.finish(at: now, revision: revision, now: now)
        case .endAt(let end):
            try item.finish(at: end, revision: revision, now: now)
        case .extend(let end):
            try item.rescheduleEnd(end, revision: revision, now: now)
        case .startAt(let date):
            try item.correctStart(date, revision: revision, now: now)
        case .correct(let span):
            try item.correct(to: span, revision: revision, now: now)
        case .skip:
            try item.skip(revision: revision, now: now)
        case .startBreak(let kind):
            try target.verify(item, now: now)
            try item.editRest(revision: revision, now: now) { ledger, bounds in
                try ledger.start(id: UUID(), kind: kind, in: bounds)
            }
        case .finishBreak(let session):
            try target.verify(item, now: now)
            try item.editRest(revision: revision, now: now) { ledger, bounds in
                try ledger.finish(session, in: bounds)
            }
        case .addBreak(let kind, let span):
            try item.editRest(revision: revision, now: now) { ledger, bounds in
                try ledger.add(id: UUID(), kind: kind, span: span, in: bounds)
            }
        case .editBreak(let session, let kind, let span):
            try item.editRest(revision: revision, now: now) { ledger, bounds in
                try ledger.correct(session, kind: kind, span: span, in: bounds)
            }
        case .deleteBreak(let session):
            try item.editRest(revision: revision, now: now) { ledger, bounds in
                try ledger.remove(session, in: bounds)
            }
        }
    }
}

enum TrackingOperation: Sendable {
    case settings(BreakPolicy, ReminderOptions)
    case enable(firstStart: Date?, history: HistorySelection?)
    case disable
    case schedule(ScheduleEdit, types: [ShiftTypeSnapshot])
    case exception(PlanChange)
    case clear(OccurrenceKey)
    case start(plan: PlannedPeriod?, at: Date?, until: Date?)
    case add(WorkInterval)
    case skip(PlannedPeriod)
    case edit(ShiftTarget, ShiftEdit)
}

struct TrackingCommand: Sendable {
    let id: UUID
    let profile: UUID
    let policyRevision: Int
    let operation: TrackingOperation
    let conflictsAccepted: Bool

    init(id: UUID = UUID(), policy: TrackingPolicy, operation: TrackingOperation, conflictsAccepted: Bool = false) {
        self.id = id
        profile = policy.profile
        policyRevision = policy.revision
        self.operation = operation
        self.conflictsAccepted = conflictsAccepted
    }
}

enum TrackingIssue: Error, Equatable {
    case conflict, unknownTarget, inactiveProfile, disabled, unresolved, activeShift, zoneInUse, historyRequired
}
