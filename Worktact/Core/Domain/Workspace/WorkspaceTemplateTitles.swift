import Foundation

/// Index live and archived titles once per profile snapshot. Captions are
/// presentation data only. All actions and filters retain the original ID.
struct WorkspaceTemplateTitles: Equatable, Sendable {
    typealias Target = WorkspaceReminder.Destination

    private let current: [Target: String]
    private let repeated: Set<String>
    private let codes: [Target: String]

    init(forms: [FormTemplate], checklists: [ChecklistTemplate]) {
        var names = [Target: String]()
        var identities = [Target: UUID]()
        for form in forms {
            names[.form(form.id)] = form.current.schema.title
            identities[.form(form.id)] = form.id
        }
        for list in checklists {
            names[.checklist(list.id)] = list.current.schema.title
            identities[.checklist(list.id)] = list.id
        }
        current = names
        var seen = Set<String>()
        var repeated = Set<String>()
        for name in names.values {
            let key = Self.normalized(name)
            if !seen.insert(key).inserted { repeated.insert(key) }
        }
        self.repeated = repeated
        let collisions = Dictionary(grouping: identities.values, by: { $0.uuidString.prefix(8) })
        // Keep the differentiating digits visible even in a narrow menu.
        // Use the entire UUID only when both the prefix and suffix collide.
        let extended = Dictionary(grouping: identities.values, by: { Self.extendedCode($0) })
        var codes = [Target: String]()
        for (target, id) in identities {
            let short = id.uuidString.prefix(8)
            if names[.form(id)] != nil && names[.checklist(id)] != nil {
                // The two namespaces may contain the same UUID.
                switch target {
                case .form: codes[target] = "F-" + id.uuidString
                case .checklist: codes[target] = "C-" + id.uuidString
                }
            } else if collisions[short]?.count == 1 {
                codes[target] = String(short)
            } else {
                let longer = Self.extendedCode(id)
                codes[target] = extended[longer]?.count == 1 ? longer : id.uuidString
            }
        }
        self.codes = codes
    }

    private static func extendedCode(_ id: UUID) -> String {
        String(id.uuidString.prefix(8)) + "…" + String(id.uuidString.suffix(4))
    }

    static func normalized(_ title: String) -> String {
        let visible = title.unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .format && $0.value != 0x2800
        }
        return String(visible).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A saved answer or run can still refer to an old name, even if that
    /// revision was not loaded on this page. Do not replace it with today's.
    func caption(_ target: Target, saved: String? = nil, reserving commands: Set<String>) -> String? {
        guard let title = saved ?? current[target] else { return nil }
        let key = Self.normalized(title)
        let reserved = commands.contains(key) || commands.contains { key.hasPrefix($0 + " · ") }
        guard title != current[target] || repeated.contains(key) || reserved || key.hasPrefix("#")
        else { return title }
        let code: String
        if let known = codes[target] {
            code = known
        } else {
            switch target {
            case .form(let id): code = "F-" + id.uuidString
            case .checklist(let id): code = "C-" + id.uuidString
            }
        }
        return "#" + code + " · " + title
    }
}
