import Foundation

enum FormEntrySource: Equatable, Sendable {
    case new(FormVersion)
    case editing(FormEntry)

    var version: FormVersion {
        switch self {
        case .new(let version): version
        case .editing(let entry): entry.version
        }
    }
}

enum FormInputIssue: Error, Equatable, Sendable {
    case missing, mismatch, syntax, sign, precision, range, clock
    case title, choices, digits, unit, lowerBound, upperBound, inverted, hint, initial
}

/// Raw text survives intermediate values such as a lone minus or a trailing comma.
/// Missing, explicit false, an empty text value and numeric zero remain distinct.
enum FormInputValue: Equatable, Sendable {
    case missing
    case raw(String)
    case selected(FormValue)
    case invalidClock(previous: FormValue?)

    init(_ value: FormValue?, locale: Locale) {
        switch value {
        case nil: self = .missing
        case .text(let string): self = .raw(string)
        case .number(let number): self = .raw(number.display(in: locale))
        case .some(let other): self = .selected(other)
        }
    }

    var text: String {
        get {
            if case .raw(let value) = self { return value }
            return ""
        }
        set { self = .raw(newValue) }
    }

    var selection: FormValue? {
        get {
            if case .selected(let value) = self { return value }
            if case .invalidClock(let value) = self { return value }
            return nil
        }
        set { self = newValue.map(Self.selected) ?? .missing }
    }

    func answer(for field: FormField, asDefault: Bool = false) throws -> FormValue? {
        let value: FormValue?
        switch (self, field.kind) {
        case (.missing, _): value = nil
        case (.invalidClock, _): throw FormInputIssue.clock
        case (.raw(let string), .line), (.raw(let string), .paragraph):
            value = .text(string)
        case (.raw(let string), .number(let rule)):
            do { value = try rule.parse(string).map(FormValue.number) }
            catch FormNumber.Problem.syntax { throw FormInputIssue.syntax }
            catch FormNumber.Problem.sign { throw FormInputIssue.sign }
            catch FormNumber.Problem.precision { throw FormInputIssue.precision }
            catch FormNumber.Problem.range { throw FormInputIssue.range }
            catch { throw FormInputIssue.mismatch }
        case (.selected(let selected), _): value = selected
        default: throw FormInputIssue.mismatch
        }
        guard let value else {
            if field.required && !asDefault { throw FormInputIssue.missing }
            return nil
        }
        do { try field.validate(value) }
        catch FormProblem.required { throw FormInputIssue.missing }
        catch { throw FormInputIssue.mismatch }
        return value
    }
}

struct FormInputDraft: Equatable, Sendable {
    let schema: FormDraft
    let responseTitles: [UUID: String]
    private let original: [UUID: FormInputValue]
    private let fields: [UUID: FormField]
    private var values: [UUID: FormInputValue]
    private var changed = Set<UUID>()
    private(set) var issues = [UUID: FormInputIssue]()

    init(_ source: FormEntrySource, locale: Locale) {
        switch source {
        case .new(let version):
            self.init(schema: version.schema, initial: version.schema.defaults, locale: locale)
        case .editing(let entry):
            self.init(schema: entry.version.schema, initial: entry.answers, locale: locale)
        }
    }

    init(preview schema: FormDraft, locale: Locale) {
        self.init(schema: schema, initial: schema.defaults, locale: locale)
    }

    private init(schema: FormDraft, initial: [FormAnswer], locale: Locale) {
        self.schema = schema
        responseTitles = schema.responseTitles(locale: locale)
        var input = [UUID: FormInputValue]()
        for answer in initial {
            input[answer.fieldID] = FormInputValue(answer.value, locale: locale)
        }
        original = input
        values = input
        var index = [UUID: FormField]()
        for field in schema.fields { index[field.id] = field }
        fields = index
        for field in schema.fields { issues[field.id] = issue(for: field) }
    }

    var modified: Bool { !changed.isEmpty }

    subscript(id: UUID) -> FormInputValue {
        get { values[id] ?? .missing }
        set {
            guard let field = fields[id] else { return }
            values[id] = newValue == .missing ? nil : newValue
            if original[id] == values[id] { changed.remove(id) } else { changed.insert(id) }
            issues[id] = issue(for: field)
        }
    }

    func issue(for field: FormField) -> FormInputIssue? {
        do { _ = try self[field.id].answer(for: field) }
        catch let issue as FormInputIssue { return issue }
        catch { return .mismatch }
        return nil
    }

    func checkedAnswers() throws -> [FormAnswer] {
        var answers = [FormAnswer]()
        for field in schema.fields {
            if let value = try self[field.id].answer(for: field) {
                answers.append(FormAnswer(fieldID: field.id, value: value))
            }
        }
        return try schema.validatedAnswers(answers)
    }
}
