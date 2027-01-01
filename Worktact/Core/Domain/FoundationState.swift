import Foundation

enum Module: String, CaseIterable, Codable, Sendable {
    case schedule, earnings, workspace
}

enum Theme: String, CaseIterable, Codable, Sendable {
    case system, light, dark
}

enum Accent: String, CaseIterable, Codable, Sendable {
    case mono, indigo, teal, orange
}

enum ProfileIcon: String, CaseIterable, Codable, Sendable {
    case briefcase, building = "building.2", laptop = "laptopcomputer", tools = "wrench.and.screwdriver", leaf
}

enum TodayCard: String, CaseIterable, Codable, Sendable {
    case progress, rest, income, upcoming, entries, mascot

    var module: Module? {
        switch self {
        case .income: .earnings
        case .upcoming: .schedule
        case .entries: .workspace
        default: nil
        }
    }
}

struct CardPlacement: Codable, Equatable, Sendable, Identifiable {
    let id: TodayCard
    var visible: Bool
    static let initial = TodayCard.allCases.map { CardPlacement(id: $0, visible: $0 != .mascot) }
}

struct WorkProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var notes = ""
    var icon = ProfileIcon.briefcase
    var color = Accent.mono
    var zone: String
    var currency: String?
    var archived = false
    var revision = 0

    init(id: UUID = UUID(), name: String = "", zone: String = TimeZone.current.identifier) {
        self.id = id
        self.name = name
        self.zone = zone
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !name.utf8.contains(0) && !notes.utf8.contains(0) &&
        TimeZone.supportsWorkIdentifier(zone) &&
        (currency.map { Locale.commonISOCurrencyCodes.contains($0) } ?? true) && revision > 0 && revision < Int.max
    }
}

struct Preferences: Codable, Equatable, Sendable {
    var theme = Theme.system
    var accent = Accent.mono
    var haptics = true
    var modules: Set<Module> = []
    var cards = CardPlacement.initial
    var weekStart: WeekStart?
    var displayFormats: RegionalPreferences?

    var formats: RegionalPreferences {
        get { displayFormats ?? RegionalPreferences() }
        set { displayFormats = newValue == RegionalPreferences() ? nil : newValue }
    }

    var hasCalendarOverrides: Bool { weekStart != nil || displayFormats != nil }

    var availableCards: [CardPlacement] {
        cards.filter { item in item.id.module.map(modules.contains) ?? true }
    }

    // The privacy control and the card editor share one persisted choice.
    var hideTodayEarnings: Bool {
        get { !cards.contains { $0.id == .income && $0.visible } }
        set {
            guard let index = cards.firstIndex(where: { $0.id == .income }) else { return }
            cards[index].visible = !newValue
        }
    }

    mutating func resetCardOrder() {
        cards = TodayCard.allCases.compactMap { id in cards.first { $0.id == id } }
    }
}

struct FoundationState: Codable, Equatable, Sendable {
    var profiles: [WorkProfile] = []
    var selected: UUID?
    var preferred: UUID?
    var preferences = Preferences()
    var revision = 0
    var archiveGaps: [UUID: [ProfileArchiveGap]]?
    var workspacePauses: [ProfileArchiveGap]?

    var current: WorkProfile? { profiles.first { $0.id == selected } }
    var active: [WorkProfile] { profiles.filter { !$0.archived } }

    /// Number the complete profile list only on a collision, so a literal
    /// numbered name cannot mask another choice. Archiving does not reorder
    /// the list. This is independent of the chronological shift selector.
    func profileCaptions(prefix: String) -> [UUID: String] {
        let names = profiles.map {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        }
        let numbered = Set(names).count != names.count
        var captions = [UUID: String]()
        for (index, profile) in profiles.enumerated() {
            let label = numbered ? prefix + " " + String(index + 1) + " · " : ""
            captions[profile.id] = label + profile.name
        }
        return captions
    }

    func validate() throws {
        let ids = Set(active.map(\.id))
        let cards = preferences.cards.map(\.id)
        guard preferences.displayFormats != RegionalPreferences(),
              revision >= 0, revision < Int.max,
              profiles.allSatisfy(\.valid), Set(profiles.map(\.id)).count == profiles.count,
              selected.map(ids.contains) ?? ids.isEmpty,
              preferred.map(ids.contains) ?? ids.isEmpty,
              Set(cards) == Set(TodayCard.allCases), cards.count == TodayCard.allCases.count
        else { throw StoreFailure.invalid }
        try validateArchives()
        if let workspacePauses {
            try ProfileArchiveGap.validate(workspacePauses, archived: !preferences.modules.contains(.workspace))
            guard let first = workspacePauses.first, first.start != nil || first.end != nil else {
                throw StoreFailure.invalid
            }
        }
    }

    mutating func apply(_ change: FoundationChange, at instant: Date? = nil) throws {
        try validate()
        var next = self
        try next.applyToDraft(change, at: instant)
        try next.validate()
        self = next
    }

    private mutating func applyToDraft(_ change: FoundationChange, at instant: Date?) throws {
        switch change {
        case .save(var profile):
            profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = profiles.firstIndex(where: { $0.id == profile.id }) {
                guard profiles[i].revision == profile.revision, profiles[i].archived == profile.archived
                else { throw StoreFailure.stale }
                profile.revision += 1
                profiles[i] = profile
            } else {
                guard profile.revision == 0, !profile.archived else { throw StoreFailure.stale }
                profile.revision = 1
                profiles.append(profile)
                selected = profile.id
            }
        case .archive(let id, let archived):
            guard let i = profiles.firstIndex(where: { $0.id == id }), profiles[i].archived != archived
            else { throw StoreFailure.stale }
            guard let instant else { throw StoreFailure.invalid }
            try recordArchive(id, archived: archived, at: instant)
            profiles[i].archived = archived
            profiles[i].revision += 1
        case .select(let id):
            guard active.contains(where: { $0.id == id }) else { throw StoreFailure.invalid }
            selected = id
        case .prefer(let id):
            guard active.contains(where: { $0.id == id }) else { throw StoreFailure.invalid }
            preferred = id
        case .configure(let settings):
            let enabled = settings.modules.contains(.workspace)
            if enabled != preferences.modules.contains(.workspace) {
                guard let instant else { throw StoreFailure.invalid }
                var pauses = workspacePauses ?? []
                if enabled {
                    // An older database may have a disabled module without a
                    // recorded stop date. Never infer runs before activation.
                    let previous = pauses.popLast()
                    pauses.append(ProfileArchiveGap(start: previous?.start, end: instant))
                } else {
                    pauses.append(ProfileArchiveGap(start: instant, end: nil))
                }
                workspacePauses = pauses
            }
            preferences = settings
        }
        if !active.contains(where: { $0.id == preferred }) { preferred = active.first?.id }
        if !active.contains(where: { $0.id == selected }) { selected = preferred }
        revision += 1
    }
}

enum FoundationChange: Sendable {
    case save(WorkProfile), archive(UUID, Bool), select(UUID), prefer(UUID), configure(Preferences)
}

enum StoreFailure: Error, Equatable {
    case stale, invalid, unsupported, damaged, tooLarge
}

struct LocalSnapshot: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable { case safety = "BeforeRestore", automatic = "Automatic" }
    let id: UUID
    let kind: Kind
    let created: Date
}

protocol FoundationRepository: Sendable {
    func open() async throws -> FoundationState
    func commit(_ change: FoundationChange, revision: Int) async throws -> FoundationState
    func export() async throws -> Data
    func snapshots() async throws -> [LocalSnapshot]
    func data(for snapshot: LocalSnapshot) async throws -> Data
    func maintainBackups() async throws
    func preview(_ data: Data) async throws -> FoundationState
    func report(_ data: Data) async throws -> BackupReport
    func restore(_ data: Data, revision: Int) async throws -> FoundationState
}
