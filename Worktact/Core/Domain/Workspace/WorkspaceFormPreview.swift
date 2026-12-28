import Foundation

/// A journal summary is independent of the machine-readable CSV and the
/// search index. Never infer defaults from a newer version of the schema.
enum WorkspaceFormPreview {
    struct Line: Equatable, Identifiable, Sendable {
        let id: UUID
        let label: String
        let value: String
        let freeText: Bool
    }

    static func lines(for entry: FormEntry, locale: Locale, yes: String, no: String) -> [Line] {
        // Stored answers are validated and ordered by their original schema.
        var answers = entry.answers.makeIterator()
        var next = answers.next()
        var lines = [Line]()
        for field in entry.version.schema.fields {
            guard let answer = next else { break }
            guard answer.fieldID == field.id else { continue }
            next = answers.next()
            let value: String
            var freeText = false
            switch answer.value {
            case .photo:
                continue
            case .text(let text):
                // Skip visual padding in the two-line excerpt only. Keep
                // exact answers, including joiners inside words, in storage.
                let excerpt = text.drop(while: { DisplayLabel.normalized(String($0)).isEmpty })
                guard !excerpt.isEmpty else { continue }
                value = String(excerpt)
                freeText = true
            case .number(let number):
                guard case .number(let rule) = field.kind else { continue }
                value = number.display(in: locale) + (rule.unit.isEmpty ? "" : " " + rule.unit)
            case .flag(let flag):
                value = flag ? yes : no
            case .choice(let id):
                guard case .choice(let choices) = field.kind, let choice = choices.first(where: { $0.id == id })
                else { continue }
                value = choice.label
            case .date, .time, .dateTime:
                guard let rendered = clock(answer.value, locale: locale) else { continue }
                value = rendered
            }
            lines.append(Line(id: field.id, label: field.label, value: value, freeText: freeText))
            if lines.count == 2 { break }
        }
        return lines
    }

    static func clock(_ value: FormValue, locale: Locale) -> String? {
        // Wall fields must not move with the phone's time zone. Instants,
        // including both sides of a clock rollback, use their recorded zone.
        let stamp = FormClockInput(value)
        let gregorian = Calendar(identifier: .gregorian)
        switch value {
        case .date(let year, let month, let day):
            guard let stamp else { return String(format: "%04d-%02d-%02d", year, month, day) }
            return stamp.instant.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                                            calendar: gregorian, timeZone: .gmt))
        case .time(let hour, let minute, let second):
            guard let stamp else { return String(format: "%02d:%02d:%02d", hour, minute, second) }
            return stamp.instant.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: locale,
                                                            calendar: gregorian, timeZone: .gmt))
        case .dateTime(let seconds, let zone):
            guard let stamp, stamp.supportsPicker else { return "\(seconds) s (Unix) [\(zone)]" }
            let style = Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale,
                                         calendar: gregorian, timeZone: stamp.zone)
            return stamp.instant.formatted(style) + " · " + zone + " · " + offset(stamp.zone, at: stamp.instant)
        default: return nil
        }
    }

    static func offset(_ zone: TimeZone, at date: Date) -> String {
        let value = zone.secondsFromGMT(for: date)
        let seconds = abs(value)
        let sign = value < 0 ? "−" : "+"
        let rest = seconds.isMultiple(of: 60) ? "" : String(format: ":%02d", seconds % 60)
        return "UTC" + sign + String(format: "%02d:%02d", seconds / 3_600, seconds / 60 % 60) + rest
    }
}
