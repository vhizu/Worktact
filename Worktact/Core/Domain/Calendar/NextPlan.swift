import Foundation

extension PlanResolver {
    /// Search sparse dates and rule boundaries without filling the intervening
    /// months. The caller supplies current and future rules and exceptions.
    func firstStart(onOrAfter instant: Date, excluding linked: (OccurrenceKey) throws -> Bool) throws -> PlannedPeriod? {
        guard let tz = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: tz)
        guard let startDay = calendar.localDay(containing: instant) else { throw PlanError.invalidRange }
        let start = startDay.adding(days: -1) ?? startDay
        var candidate: PlannedPeriod?
        func consider(_ day: LocalDay) throws {
            let dates = try calendar.coverage(from: day, through: day)
            guard let range = dates.envelope, range.end > instant else { return }
            for period in try resolve(in: range).periods where dates.contains(period.span.start) && period.span.start >= instant {
                if let known = candidate, period.span.start >= known.span.start { break }
                if try !linked(period.id) {
                    candidate = period
                    break
                }
            }
        }
        var destinations = Set<LocalDay>()
        for change in changes {
            switch change.operation {
            case .absence: continue
            case .extra(_,_,let span), .replace(_,_,let span):
                if span.start >= instant, let day = calendar.localDay(containing: span.start) {
                    destinations.insert(day)
                }
            }
        }
        for day in destinations.sorted() {
            try Task.checkCancellation()
            if let candidate, let known = calendar.localDay(containing: candidate.span.start),
               day > (known.adding(days: 1) ?? known) { break }
            try consider(day)
        }
        let rules = versions.sorted { $0.effective < $1.effective }
        for (index, rule) in rules.enumerated() {
            let lower = max(start,rule.effective)
            let upper = rules.indices.contains(index + 1) ? rules[index + 1].effective : nil
            func relevant(_ date: LocalDay) -> Bool {
                if let upper, date >= upper { return false }
                if let candidate, let known = calendar.localDay(containing: candidate.span.start),
                   date > (known.adding(days: 1) ?? known) { return false }
                return true
            }
            guard relevant(lower) else { continue }
            switch rule.pattern {
            case .manual(let dates):
                for day in dates.keys.sorted() where day >= lower {
                    guard relevant(day) else { break }
                    try Task.checkCancellation()
                    try consider(day)
                }
            case .cycle(_, let days), .weekly(let days):
                guard days.contains(where: { !$0.isEmpty }) else { continue }
                var day = lower
                while relevant(day) {
                    try Task.checkCancellation()
                    if let slots = try rule.pattern.value(on: day), !slots.isEmpty {
                        try consider(day)
                    }
                    guard let next = day.adding(days: 1) else { break }
                    day = next
                }
            }
        }
        return candidate
    }
}
