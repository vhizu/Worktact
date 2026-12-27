import Foundation

struct PlanWindow: Equatable, Sendable {
    let periods: [PlannedPeriod]
    let absences: [OccurrenceKey: String]
    let warnings: [Warning]
    var restDays: [UUID: Set<LocalDay>] = [:]

    enum Warning: Equatable, Sendable {
        case skippedTime(OccurrenceKey)
        case repeatedTime(OccurrenceKey)
        case missingTarget(OccurrenceKey)
    }

    func active(at instant: Date) -> [PlannedPeriod] { periods.filter { $0.span.contains(instant) } }
    func next(after instant: Date) -> PlannedPeriod? { periods.first { $0.span.start > instant } }

    static func conflicts(in periods: [PlannedPeriod], involving profile: UUID? = nil) throws -> Set<OccurrenceKey> {
        var open: [PlannedPeriod] = []
        var seen: [OccurrenceKey: PlannedPeriod] = [:]
        var conflicts = Set<OccurrenceKey>()
        for item in periods.sorted(by: { $0.span.start < $1.span.start }) {
            if let prior = seen[item.id] {
                guard prior == item else { throw PlanError.duplicate }
                continue
            }
            seen[item.id] = item
            open.removeAll { $0.span.end <= item.span.start }
            for previous in open {
                if let profile, previous.id.profile != profile, item.id.profile != profile { continue }
                conflicts.insert(item.id)
                conflicts.insert(previous.id)
            }
            open.append(item)
        }
        return conflicts
    }
}

/// Pure bounded resolution. Pass only the relevant rule versions and changes.
/// A lookup includes continuations starting before the requested range.
struct PlanResolver: Sendable {
    let profile: UUID
    let zone: String
    let versions: [PlanVersion]
    let changes: [PlanChange]

    func resolve(in range: WorkInterval) throws -> PlanWindow {
        guard let timeZone = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: timeZone)
        let days = try calendar.civilBounds(in: range)
        let start = days.lowerBound
        let finish = days.upperBound
        let rules = versions.sorted { $0.effective < $1.effective }
        guard Set(rules.map(\.id)).count == rules.count,
              Set(rules.map(\.effective)).count == rules.count,
              Set(changes.map(\.id)).count == changes.count else { throw PlanError.duplicate }
        var edited = Set<OccurrenceKey>()
        var cancellations: [OccurrenceKey: String] = [:]
        var removed: [OccurrenceKey: String] = [:]
        var result: [PlannedPeriod] = []
        var restDays = Set<LocalDay>()
        var issues: [PlanWindow.Warning] = []
        for change in changes {
            guard change.id.profile == profile else { throw PlanError.wrongProfile }
            guard !change.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PlanError.invalidChange
            }
            if case let .rule(version, day, slot, period) = change.id.origin {
                let rule = rules.last { $0.effective <= day }
                let slots = try rule?.pattern.value(on: day) ?? []
                let exists = rule?.id == version && slots.contains {
                    $0.id == slot && $0.type.periods.contains { $0.id == period }
                }
                if !exists {
                    // Keep the unresolved edit for review without inventing a new shift.
                    issues.append(.missingTarget(change.id))
                    continue
                }
                edited.insert(change.id)
            }
            switch (change.id.origin, change.operation) {
            case (.rule, .absence):
                cancellations[change.id] = change.reason
            case let (.rule, .replace(title, color, span)), let (.extra, .extra(title, color, span)):
                guard color <= 0xFFFFFF, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw PlanError.invalidChange }
                if span.overlaps(range) {
                    let source: PlannedPeriod.Source = edited.contains(change.id) ? .replacement : .extra
                    result.append(PlannedPeriod(id: change.id, title: title, colorRGB: color, span: span,
                                                zone: zone, typeVersion: nil, source: source,
                                                repeatedStart: nil, repeatedEnd: nil))
                }
            default: throw PlanError.invalidChange
            }
        }

        for (index, rule) in rules.enumerated() where rule.effective <= finish {
            let lookback = try rule.largestOffset()
            let earliest = start.adding(days: -lookback) ?? rule.effective
            var day = max(earliest, rule.effective)
            let next = index + 1 < rules.count ? rules[index + 1].effective : nil
            // Sparse rules can have a long lookback for a single overnight
            // or multi-day slot. Only explicit manual dates can contribute.
            var manual: [LocalDay]?
            if case .manual(let dates) = rule.pattern {
                manual = dates.keys.filter { $0 >= day && $0 <= finish }.sorted(by: >)
                guard let first = manual?.popLast() else { continue }
                day = first
            }
            while day <= finish && (next.map { day < $0 } ?? true) {
                let slots = try rule.pattern.value(on: day)
                if day >= start, slots?.isEmpty == true { restDays.insert(day) }
                for slot in slots ?? [] {
                    for period in slot.type.periods {
                        let key = OccurrenceKey(profile: profile, origin: .rule(
                            version: rule.id, day: day, slot: slot.id, period: period.id))
                        if edited.contains(key), cancellations[key] == nil { continue }
                        guard let endDay = day.adding(days: period.endDayOffset) else {
                            // A repeating rule can eventually reach the end of the civil calendar.
                            issues.append(.skippedTime(key))
                            continue
                        }
                        guard endDay >= start else { continue }
                        do {
                            let resolved = try calendar.interval(on: day, start: period.start,
                                                                 end: period.end, endDayOffset: period.endDayOffset)
                            guard resolved.interval.overlaps(range) else { continue }
                            if let reason = cancellations[key] {
                                removed[key] = reason
                                continue
                            }
                            if resolved.secondStart != nil || resolved.secondEnd != nil {
                                issues.append(.repeatedTime(key))
                            }
                            result.append(PlannedPeriod(id: key, title: slot.type.name, colorRGB: slot.type.colorRGB,
                                                        span: resolved.interval, zone: zone, typeVersion: slot.type.versionID,
                                                        source: .rule, repeatedStart: resolved.secondStart,
                                                        repeatedEnd: resolved.secondEnd))
                        } catch WorkCalendar.ResolutionError.nonexistentTime, WorkCalendar.ResolutionError.nonexistentDay {
                            if let upper = try? calendar.resolve(period.end, on: endDay), upper.date <= range.start {
                                continue
                            }
                            if let lower = try? calendar.resolve(period.start, on: day), lower.date >= range.end {
                                continue
                            }
                            issues.append(.skippedTime(key))
                        }
                    }
                }
                guard day < finish, let tomorrow = manual == nil ? day.adding(days: 1) : manual?.popLast() else { break }
                day = tomorrow
            }
        }
        result.sort { a, b in
            a.span.start == b.span.start ? a.id.storageKey < b.id.storageKey : a.span.start < b.span.start
        }
        return PlanWindow(periods: result, absences: removed, warnings: issues,
                          restDays: restDays.isEmpty ? [:] : [profile:restDays])
    }
}
