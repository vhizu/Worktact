import Foundation

enum FormControlKind: CaseIterable, Hashable, Sendable {
    case line, paragraph, number, flag, choice, date, time, dateTime, photo

    init(_ kind: FormField.Kind) {
        switch kind {
        case .line: self = .line
        case .paragraph: self = .paragraph
        case .number: self = .number
        case .flag: self = .flag
        case .choice: self = .choice
        case .date: self = .date
        case .time: self = .time
        case .dateTime: self = .dateTime
        case .photo: self = .photo
        }
    }
}

struct FormFieldDraft: Equatable, Sendable, Identifiable {
    let id: UUID
    var label: String
    var control: FormControlKind
    var required: Bool
    var hint: String
    var choices = [FormChoice]()
    var fractional = false
    var digits = ""
    var signed = false
    var unit = ""
    var minimum = ""
    var maximum = ""
    private var initialByKind = [FormControlKind: FormInputValue]()

    init(field: FormField, locale: Locale) {
        id = field.id
        label = field.label
        control = FormControlKind(field.kind)
        required = field.required
        hint = field.hint
        switch field.kind {
        case .number(let rule):
            fractional = rule.precision > 0
            if fractional { digits = String(rule.precision) }
            signed = rule.signed
            unit = rule.unit
            minimum = rule.minimum?.display(in: locale) ?? ""
            maximum = rule.maximum?.display(in: locale) ?? ""
        case .choice(let options): choices = options
        default: break
        }
        if let initial = field.initial { initialByKind[control] = FormInputValue(initial, locale: locale) }
    }

    var initial: FormInputValue {
        get { initialByKind[control] ?? .missing }
        set { initialByKind[control] = newValue == .missing ? nil : newValue }
    }

    mutating func removeChoice(id: UUID) {
        choices.removeAll { $0.id == id }
        if initialByKind[.choice]?.selection == .choice(id) { initialByKind[.choice] = nil }
    }

    private func numberRule() throws -> FormNumberRule {
        var precision = 0
        if fractional {
            guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(digits), n > 0
            else { throw FormInputIssue.digits }
            precision = n
        }
        guard unit.isEmpty || unit.isFormLabel else { throw FormInputIssue.unit }
        let parser = FormNumberRule(precision: precision, signed: signed, unit: unit)
        var rule = parser
        do { rule.minimum = try parser.parse(minimum) } catch { throw FormInputIssue.lowerBound }
        do { rule.maximum = try parser.parse(maximum) } catch { throw FormInputIssue.upperBound }
        do { try rule.validate() } catch { throw FormInputIssue.inverted }
        return rule
    }

    func kind() throws -> FormField.Kind {
        switch control {
        case .line: return .line
        case .paragraph: return .paragraph
        case .number: return .number(try numberRule())
        case .flag: return .flag
        case .choice:
            let probe = FormField(id: id, label: "•", kind: .choice(choices))
            do { try FormDraft(title: probe.label, fields: [probe]).validate() }
            catch { throw FormInputIssue.choices }
            return probe.kind
        case .date: return .date
        case .time: return .time
        case .dateTime: return .dateTime
        case .photo: return .photo
        }
    }

    func checkedField() throws -> FormField {
        guard label.isFormLabel else { throw FormInputIssue.title }
        guard !hint.utf8.contains(0) else { throw FormInputIssue.hint }
        var field = try FormField(id: id, label: label, kind: kind(), required: required, hint: hint)
        do { field.initial = try initial.answer(for: field, asDefault: true) }
        catch FormInputIssue.missing { throw FormInputIssue.initial }
        try FormDraft(title: field.label, fields: [field]).validate()
        return field
    }

    var issue: FormInputIssue? {
        do { _ = try checkedField() }
        catch let issue as FormInputIssue { return issue }
        catch { return .mismatch }
        return nil
    }
}
