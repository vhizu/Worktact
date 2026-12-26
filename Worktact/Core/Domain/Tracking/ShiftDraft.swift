import Foundation

/// A display-only clock. Hours are not wrapped at midnight.
enum ShiftDisplay {
    static func worked(elapsed: TimeInterval, rest: TimeInterval, exact: TimeInterval?,
                       concurrent: Bool = false) -> TimeInterval? {
        guard let exact else { return nil }
        // Overlapping shifts can contain both work and rest at the same
        // instant. In that case the two unions are not a partition.
        if concurrent { return exact.rounded(.down) }
        return max(0, elapsed.rounded(.down) - rest.rounded(.down))
    }

    static func duration(_ seconds: TimeInterval, countdown: Bool = false) -> String {
        let rounded = seconds.rounded(countdown ? .up : .down)
        guard rounded.isFinite, rounded >= 0, rounded < Double(Int.max) else { return "–" }
        let total = Int(rounded)
        let minutes = (total / 60) % 60
        let remainder = total % 60
        return String(format: "%02lld:%02lld:%02lld", Int64(total / 3600), Int64(minutes), Int64(remainder))
    }

    static func stamp(_ date: Date, zone: String, exact: Bool = false, fractions: Bool = false) -> String {
        let tz = TimeZone(identifier: zone) ?? .gmt
        var style = Date.FormatStyle(date: .abbreviated, time: exact ? .standard : .shortened, timeZone: tz)
        if exact && fractions && date.timeIntervalSinceReferenceDate.rounded(.down) != date.timeIntervalSinceReferenceDate {
            style = style.secondFraction(.fractional(3))
        }
        let calendar = WorkCalendar(timeZone: tz)
        if let day = calendar.localDay(containing: date), let time = calendar.wallTime(at: date),
           let resolved = try? calendar.resolve(time, on: day), resolved.secondOccurrence != nil {
            style = style.timeZone(.iso8601(.short))
        }
        return date.formatted(style)
    }

    static func interval(_ span: WorkInterval, zone: String, exact: Bool = false, fractions: Bool = false) -> String {
        stamp(span.start, zone: zone, exact: exact, fractions: fractions) + " – " +
        stamp(span.end, zone: zone, exact: exact, fractions: fractions)
    }

    static func offDays(before next: PlannedPeriod, from now: Date) -> Int? {
        guard let tz = TimeZone(identifier: next.zone) else { return nil }
        let calendar = WorkCalendar(timeZone: tz)
        guard let today = calendar.localDay(containing: now),
              let date = calendar.localDay(containing: next.span.start),
              let distance = today.distance(to: date) else { return nil }
        return max(0, distance - 1)
    }
}

enum ShiftDraftMode: Equatable {
    case add
    case start
    case finish
    case adjustStart
    case deadline
    case correct
    case rest(BreakSession?)

    var showsStart: Bool {
        switch self {
        case .finish, .deadline: false
        default: true
        }
    }

    var showsEnd: Bool {
        switch self {
        case .adjustStart: false
        default: true
        }
    }
}

struct ShiftDraft: Identifiable, Equatable {
    let id = UUID()
    let mode: ShiftDraftMode
    let source: ActualShift?
    let policy: TrackingPolicy
    let zone: String
    var start: Date
    var end: Date
    var kind: UUID?
    var hasEnd = true

    init(_ mode: ShiftDraftMode, policy: TrackingPolicy, source: ActualShift? = nil, now: Date = .now) {
        self.mode = mode
        self.source = source
        self.policy = policy
        zone = source?.zone ?? policy.zone
        let bounds = try? source?.bounds(at: now)
        let limit = bounds?.end ?? now
        let origin = bounds?.start ?? now
        start = origin
        end = limit
        switch mode {
        case .rest(let entry):
            let types = source?.rest.policy
            kind = entry?.kindID ?? types?.defaultKind ?? types?.kinds.first?.id
            start = entry?.start ?? max(origin, limit.addingTimeInterval(-60))
            end = entry?.end ?? limit
        case .add:
            start = now.addingTimeInterval(-3600)
        case .deadline:
            if case .working(_, let deadline) = source?.phase {
                end = deadline ?? now.addingTimeInterval(3600)
            }
        case .start:
            end = now.addingTimeInterval(3600)
            hasEnd = false
        default: break
        }
    }

    var includesEnd: Bool { mode.showsEnd && hasEnd }

    /// Validate against a disposable copy with the same mutation that will
    /// run in the transaction. Changes never reach the original shift.
    func operation(now: Date) throws -> TrackingOperation {
        if mode == .add {
            guard let span = WorkInterval(start: start, end: end), end <= now else {
                throw TrackingError.invalidWindow
            }
            return .add(span)
        }
        if mode == .start {
            guard start <= now, !hasEnd || end > now else { throw TrackingError.invalidWindow }
            return .start(plan: nil, at: start, until: hasEnd ? end : nil)
        }
        guard var item = source, item.profile == policy.profile else { throw TrackingError.wrongProfile }
        let edit: ShiftEdit
        switch mode {
        case .finish:
            edit = .endAt(end)
        case .adjustStart:
            edit = .startAt(start)
        case .deadline:
            edit = .extend(end)
        case .correct:
            guard let span = WorkInterval(start: start, end: end) else { throw TrackingError.invalidWindow }
            edit = .correct(span)
        case .rest(let entry):
            guard let kind else { throw RestError.unknownKind }
            guard let span = WorkInterval(start: start, end: end) else { throw RestError.invalidTime }
            if let entry {
                edit = .editBreak(entry.id, kind, span)
            } else {
                edit = .addBreak(kind, span)
            }
        case .add, .start: throw TrackingError.invalid
        }
        let target = ShiftTarget(item)
        try edit.apply(to: &item, target: target, now: now)
        return .edit(target, edit)
    }
}
