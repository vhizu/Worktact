import Foundation

struct PayVersionDraft: Equatable, Sendable {
    enum Overlap: Hashable, Sendable { case stack, reject, priority }

    let id = UUID()
    let zone: String
    let originalCurrency: String?
    let originalZone: String?
    let earliest: Date?
    var currency: String
    var currencyConfirmed = false
    var zoneConfirmed = false
    var combined = false
    var bases: [PayComponentDraft] = []
    var additions: [PayComponentDraft] = []
    var deductions: [PayComponentDraft] = []
    var rounding: PayRounding.Mode?
    var scale: Int?
    var overlap: Overlap?
    var priority: [UUID] = []
    var nightStart = ""
    var nightEnd = ""
    var specialDays: Set<LocalDay> = []
    // A date edit invalidates consent before the UI can request a save.
    var effective: Date {
        didSet {
            if effective != oldValue { confirmed = false }
        }
    }
    var confirmed = false

    init(zone: String, currencyCode: String?, source: PayTimeline.Version?, now: Date,
         replacingFuture: Bool = false) {
        self.zone = zone
        originalZone = source?.zone
        originalCurrency = source?.rules.currency.code ?? currencyCode
        earliest = replacingFuture ? nil : source?.effective
        currency = source?.rules.currency.code ?? currencyCode ?? ""
        let lower = max(now, source?.effective ?? now)
        effective = Date(timeIntervalSinceReferenceDate: (lower.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 3600)
        guard let source else { return }
        if replacingFuture { effective = source.effective }
        let rules = source.rules
        let names = Dictionary(source.labels.map { ($0.component, $0.text) }, uniquingKeysWith: { first, _ in first })
        func named(_ row: PayComponentDraft) -> PayComponentDraft {
            var result = row
            result.name = names[row.id] ?? ""
            return result
        }
        bases = rules.bases.map(PayComponentDraft.init).map(named)
        combined = bases.count > 1
        additions = rules.additions.map(PayComponentDraft.init).map(named)
        deductions = rules.deductions.map(PayComponentDraft.init).map(named)
        rounding = rules.rounding.mode
        scale = rules.rounding.scale
        switch rules.overlap {
        case .stack: overlap = .stack
        case .reject: overlap = .reject
        case .highestFirst(let ids): overlap = .priority; priority = ids
        }
        if let night = source.night {
            nightStart = Self.text(night.start)
            nightEnd = Self.text(night.end)
        }
        specialDays = source.specialDays
    }

    var hours: [PayComponentDraft] { bases.filter { $0.kind == .hourly } }
    var premiums: [PayComponentDraft] { additions.filter { $0.enabled && $0.kind.premium } }
    var requiresNight: Bool { premiums.contains { $0.marks.contains(.night) } }
    var requiresSpecialDays: Bool { premiums.contains { $0.marks.contains(.specialDay) } }
    var currencyChanged: Bool { originalCurrency.map { currency != $0 } ?? false }
    var zoneChanged: Bool { originalZone.map { zone != $0 } ?? false }
    var orderedPremiums: [UUID] {
        let ids = premiums.map(\.id)
        return priority.filter(ids.contains) + ids.filter { !priority.contains($0) }
    }

    static func text(_ time: WallTime) -> String {
        var text = String(format: "%02d:%02d", time.hour, time.minute)
        if time.second != 0 { text += String(format: ":%02d", time.second) }
        return text
    }

    static func wall(_ text: String) -> WallTime? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), parts.allSatisfy({
            $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) }
        }), let hour = Int(parts[0]), let minute = Int(parts[1]) else { return nil }
        return WallTime(hour: hour, minute: minute, second: parts.count == 3 ? Int(parts[2]) ?? -1 : 0)
    }

    private func nightBand() throws -> NightBand? {
        guard requiresNight else { return nil }
        guard let start = Self.wall(nightStart), let end = Self.wall(nightEnd), start != end else {
            throw PayDraftIssue.night
        }
        return NightBand(start: start, end: end)
    }

    func isFuture(_ now: Date) -> Bool {
        effective > now && (earliest.map { effective > $0 } ?? true)
    }

    /// Preview uses the same recipe as save. It does not imply consent to a date or currency change.
    func version(forSaveAt now: Date? = nil) throws -> PayTimeline.Version {
        if let now {
            guard confirmed && isFuture(now) else { throw PayDraftIssue.effective }
            if currencyChanged && !currencyConfirmed { throw PayDraftIssue.currency }
            if zoneChanged && !zoneConfirmed { throw PayDraftIssue.zoneChange }
        }
        guard combined ? bases.count >= 2 : bases.count == 1 else {
            throw combined ? PayDraftIssue.combined : PayDraftIssue.system
        }
        guard let currency = try? PayCurrency(currency) else { throw PayDraftIssue.currency }
        let extra = additions.filter(\.enabled)
        let withheld = deductions.filter(\.enabled)
        let rows = bases + extra + withheld
        let hourly = Set(hours.map(\.id))
        for row in rows { try row.validate(hourly: hourly) }
        guard let rounding, let scale else { throw PayDraftIssue.rounding }
        let selection: PayOverlap
        switch overlap {
        case .stack: selection = .stack
        case .reject: selection = .reject
        case .priority: selection = .highestFirst(orderedPremiums)
        case nil:
            guard premiums.count < 2 else { throw PayDraftIssue.overlap }
            selection = .reject
        }
        let rules = try PayRules(
            currency: currency, rounding: PayRounding(scale: scale, mode: rounding),
            overlap: selection,
            bases: bases.map { try PayComponent(id: $0.id, formula: $0.base(currency)) },
            additions: extra.map { try PayComponent(id: $0.id, formula: $0.addition(currency)) },
            deductions: withheld.map { try PayComponent(id: $0.id, formula: $0.deduction(currency)) }
        )
        let version = try PayTimeline.Version(
            id: id, effective: effective, rules: rules, zone: zone, night: nightBand(),
            specialDays: specialDays, labels: rows.map { .init(component: $0.id, text: $0.name) }
        )
        _ = try version.editorTimeline()
        return version
    }
}

/// Display only. The persisted labels and the IDs used for calculation stay unchanged.
struct PayComponentLabels: Sendable {
    private(set) var rows = [UUID: PayComponentDraft]()
    private(set) var names = [UUID: String]()
    private(set) var titles = [UUID: String]()
    private(set) var rates = [UUID: String]()
    private(set) var hourlySources = [UUID: String]()
    let hourlyIDs: Set<UUID>
    let numbered: Bool

    init(_ draft: PayVersionDraft) {
        func key(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        }
        // Number the whole recipe on a collision so a literal numbered
        // name cannot impersonate a generated one. Priority is independent.
        let optional = draft.additions + draft.deductions
        let active = draft.bases + optional.filter(\.enabled)
        hourlyIDs = Set(draft.hours.map(\.id))
        numbered = Set(active.map { key($0.name) }).count < active.count
        var used = Set<String>()
        // Disabled rows are not saved. Their presence must not change the
        // references in the preview or a subsequently reopened version.
        for (index, row) in (active + optional.filter { !$0.enabled }).enumerated() {
            var name = row.name
            if numbered || used.contains(key(name)) {
                var position = index + 1
                repeat {
                    name = "№ " + String(position) + " · " + row.name
                    position += 1
                } while used.contains(key(name))
            }
            used.insert(key(name))
            let value = (try? PayComponentDraft.number(row.amount).decimal.description) ?? row.amount
            let unit = row.kind.isPercent ? "%" : draft.currency
            let rate = value.isEmpty ? name : [name, value + (unit.isEmpty ? "" : " " + unit)].joined(separator: " · ")
            rows[row.id] = row
            names[row.id] = name
            rates[row.id] = rate
            titles[row.id] = name == row.name ? name : rate
        }
        for row in draft.additions where row.kind == .premiumPercent {
            if let id = row.source, hourlyIDs.contains(id) { hourlySources[row.id] = rates[id] }
        }
    }
}

extension PayVersionDraft {
    var componentLabels: PayComponentLabels { PayComponentLabels(self) }
    var componentTitles: [UUID: String] { componentLabels.titles }
}

extension PayTimeline.Version {
    var componentLabels: PayComponentLabels {
        PayVersionDraft(zone: zone, currencyCode: nil, source: self, now: effective).componentLabels
    }

    var componentTitles: [UUID: String] { componentLabels.titles }

    /// A disposable, single-version timeline, never the caller's history.
    func editorTimeline() throws -> PayTimeline {
        var timeline = PayTimeline(profile: UUID())
        try timeline.apply(.init(id: UUID(), recorded: effective, retiring: nil,
                                 replacement: self, historicalReason: nil))
        return timeline
    }
}
