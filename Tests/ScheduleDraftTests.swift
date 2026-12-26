import Foundation
import Testing
@testable import Worktact

struct ScheduleDraftTests {
    private let profile = UUID()
    private let clock = WorkCalendar(timeZone: .gmt)
    private func day(_ n: Int) throws -> LocalDay {
        try #require(LocalDay(year: 2027, month: 1, day: n))
    }
    private func type(_ start: Int = 8, _ end: Int = 16, offset: Int = 0,
                      id: UUID = UUID()) throws -> ShiftTypeSnapshot {
        let a = try #require(WallTime(hour: start))
        let b = try #require(WallTime(hour: end))
        let p = WallPeriod(id: UUID(), start: a, end: b, endDayOffset: offset)
        return ShiftTypeSnapshot(typeID: id, versionID: UUID(), name: "Sample", colorRGB: 42, periods: [p])
    }
    private func resolver(_ versions: [PlanVersion], changes: [PlanChange] = []) -> PlanResolver {
        PlanResolver(profile: profile, zone: "UTC", versions: versions, changes: changes)
    }

    @Test func outsidePreviewFindsPeerCyclesAndSparseManualDaysYearsLater() throws {
        let start = try day(1)
        let now = try clock.dayInterval(on: start).start
        let slot = try DaySlot(id: UUID(), type: type())
        let rule = PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: [[slot]]))
        let distant = try #require(start.adding(days: 1500))
        let cycle = Array(repeating: [DaySlot](), count: 24) + [[slot]]
        let otherRules = [
            PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: cycle)),
            PlanVersion(id: UUID(), effective: start, pattern: .manual([distant:[slot]]))
        ]
        for (index, otherRule) in otherRules.enumerated() {
            let other = PlanResolver(profile: UUID(), zone: "UTC", versions: [otherRule], changes: [])
            let result = try resolver([]).propose(.insert(rule), now: now, peers: [other], otherProfiles: {
                try other.resolve(in: $0).periods
            })
            let conflict = try #require(result.outsideConflict)
            #expect(clock.localDay(containing: conflict.start) == (index == 0 ? start.adding(days: 24) : distant))
            #expect(result.conflicts.contains { $0.profile == other.profile })
            #expect(result.conflicts.contains { $0.profile == profile })
        }
    }

    @Test func differentSparseCyclesMeetBeyondASeasonalWindow() throws {
        let start = try day(1)
        let now = try clock.dayInterval(on: start).start
        let slot = try DaySlot(id: UUID(), type: type())
        func sparse(_ count: Int) -> PlanVersion {
            let cycle = Array(repeating: [DaySlot](), count: count - 1) + [[slot]]
            return PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: cycle))
        }
        for (left, right) in [(23, 29), (61, 67)] {
            let peer = PlanResolver(profile: UUID(), zone: "UTC", versions: [sparse(right)], changes: [])
            let proposal = try resolver([]).propose(.insert(sparse(left)), now: now, peers: [peer], otherProfiles: {
                try peer.resolve(in: $0).periods
            })
            let witness = try #require(proposal.outsideConflict)
            #expect(clock.localDay(containing: witness.start) == start.adding(days: left * right - 1))
            #expect(proposal.conflicts.count == 2)
            #expect(proposal.checkedUntil > proposal.previewRange.end)
            if left == 61 { #expect(proposal.checkedUntil < witness.start) }
        }
    }

    @Test func denseDisjointDailyWindowsDoNotExhaustTheDistantPairSearch() throws {
        let start = try day(1)
        let now = try clock.dayInterval(on: start).start
        let shared = try DaySlot(id: UUID(), type: type(9, 10))
        func dense(_ count: Int, _ hour: Int) throws -> PlanVersion {
            let regular = try DaySlot(id: UUID(), type: type(hour, hour + 1))
            let cycle = Array(repeating: [regular], count: count - 1) + [[shared]]
            return PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: cycle))
        }
        let peer = try PlanResolver(profile: UUID(), zone: "UTC", versions: [dense(67, 16)], changes: [])
        let proposal = try resolver([]).propose(.insert(dense(61, 6)), now: now, peers: [peer], otherProfiles: {
            try peer.resolve(in: $0).periods
        })
        let witness = try #require(proposal.outsideConflict)
        #expect(clock.localDay(containing: witness.start) == start.adding(days: 4086))
        #expect(proposal.conflicts.count == 2 && proposal.checkedUntil < witness.start)
    }

    @Test func splitShiftGapsAndUTCNamesPreserveSupplementalSearchBudget() throws {
        let start = try day(1)
        let now = try clock.dayInterval(on: start).start
        let shared = try DaySlot(id: UUID(), type: type(9, 10))
        let early = try DaySlot(id: UUID(), type: type(6, 7))
        let late = try DaySlot(id: UUID(), type: type(18, 19))
        let other = try DaySlot(id: UUID(), type: type(16, 17))
        let own = PlanVersion(id: UUID(), effective: start, pattern: .cycle(
            anchor: start, days: Array(repeating: [early, late], count: 60) + [[shared]]))
        let next = PlanVersion(id: UUID(), effective: start, pattern: .cycle(
            anchor: start, days: Array(repeating: [other], count: 66) + [[shared]]))
        let peer = PlanResolver(profile: UUID(), zone: "GMT", versions: [next], changes: [])
        let proposal = try resolver([]).propose(.insert(own), now: now, peers: [peer], otherProfiles: {
            try peer.resolve(in: $0).periods
        })
        let witness = try #require(proposal.outsideConflict)
        #expect(clock.localDay(containing: witness.start) == start.adding(days: 4086))
        #expect(proposal.conflicts.count == 2)
    }

    @Test func outgoingNightStillConflictsAfterDistantVersionSwitch() throws {
        let start = try day(2)
        let now = try clock.dayInterval(on: day(1)).start
        let boundary = try #require(start.adding(days: 1500))
        let midnight = try clock.dayInterval(on: boundary).start
        let off = PlanVersion(id: UUID(), effective: boundary, pattern: .manual([:]))
        let slot = try DaySlot(id: UUID(), type: type(20, 8, offset: 1))
        let rule = PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: [[slot]]))
        let other = UUID()
        let key = OccurrenceKey(profile: other, origin: .extra(UUID()))
        for hour in [7, 8] {
            let range = try #require(WorkInterval(start: midnight.addingTimeInterval(Double(hour) * 3600),
                                                 end: midnight.addingTimeInterval(9 * 3600)))
            let extra = PlanChange(id: key, reason: "Test", operation: .extra("Extra", 0, range))
            let peer = PlanResolver(profile: other, zone: "UTC", versions: [], changes: [extra])
            let proposal = try resolver([off]).propose(.insert(rule), now: now, peers: [peer], otherProfiles: {
                try peer.resolve(in: $0).periods
            })
            #expect(proposal.conflicts.contains(key) == (hour == 7))
            #expect(proposal.conflicts.count == (hour == 7 ? 2 : 0))
            if hour == 7 { #expect(proposal.outsideConflict?.end == midnight.addingTimeInterval(8 * 3600)) }
        }
    }

    @Test func sampleIsOnlyADraftAndTemplateEditDoesNotRewriteHistory() throws {
        let initial = try type()
        let later = try type(20,8,offset: 1,id: initial.typeID)
        var draft = try ScheduleDraft(effective: day(1))
        draft.fill(.threeThree, with: initial)
        let old = try draft.version()
        draft.useNewType(later)
        try draft.moveDay(from: 1, to: 5)
        #expect(draft.cycle.map(\.count) == [1,1,0,0,0,1])
        #expect(draft.cycle.first?.first?.type == later)
        let past = try old.pattern.value(on: day(1))
        #expect(past?.first?.type == initial)
        draft.mode = .week
        draft.week[0] = draft.cycle[0]
        let monday = try draft.version().pattern.value(on: day(4))
        #expect(monday?.first?.type == later)
        draft.mode = .manual
        draft.manual[try day(5)] = draft.cycle[1]
        let calendar = try draft.version()
        let missing = try calendar.pattern.value(on: day(6))
        #expect(missing == nil)
        #expect(draft.cycle.count == 6)
    }

    @Test func anchorDoesNotDefineEffectiveDateAndPreviewMatchesRealResolver() throws {
        var draft = try ScheduleDraft(effective: day(3))
        draft.anchor = try day(1)
        try draft.fill(.twoTwo, with: type())
        let version = try draft.version()
        let now = try clock.dayInterval(on: day(3)).start
        let proposed = try resolver([]).propose(.insert(version), now: now)
        let preview = try resolver(proposed.versions).resolve(in: proposed.previewRange)
        #expect(preview == proposed.window)
        #expect(preview.periods.count == 6)
        let first = try #require(preview.periods.first)
        let start = try day(5)
        #expect(clock.localDay(containing: first.span.start) == start)
        let total = try preview.summary(in: proposed.previewRange)
        #expect(total.seconds == 48 * 3600)
    }

    @Test func futureVersionMayBeRevisedAndCancelledWithoutLosingNightOrExtra() throws {
        var base = try ScheduleDraft(effective: day(1))
        try base.fill(.twoTwo, with: type(20,8,offset: 1))
        let original = try base.version()
        let today = try clock.dayInterval(on: day(2))
        let now = today.end.addingTimeInterval(-30)
        var draft = try ScheduleDraft(effective: day(3))
        try draft.fill(.fiveTwo, with: type())
        let future = try draft.version()
        let extra = PlanChange(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), reason: "Extra",
                               operation: .extra("Sample", 3, try clock.dayInterval(on: day(4))))
        let baseResolver = resolver([original], changes: [extra])
        let first = try baseResolver.propose(.insert(future), now: now)
        let incoming = try #require(first.window.periods.first)
        #expect(incoming.span.contains(now))
        #expect(first.conflicts.contains(extra.id))
        let edited = try ScheduleDraft(effective: day(5), copying: future).version()
        let second = try resolver(first.versions, changes: [extra]).propose(
            .revise(futureID: future.id, replacement: edited), now: now)
        #expect(second.versions == [original, edited])
        #expect(second.affectedSince == future.effective)
        let restored = try resolver(second.versions, changes: [extra]).propose(
            .cancel(futureID: edited.id), now: now)
        #expect(restored.versions == [original])
        let boundary = try clock.dayInterval(on: day(3))
        let check = try resolver(restored.versions, changes: [extra]).resolve(in: boundary)
        #expect(check.periods.first == incoming)
        let all = try resolver(second.versions, changes: [extra]).resolve(in: first.previewRange)
        #expect(all.periods.contains { $0.id == extra.id })
        #expect(throws: PlanError.invalidChange) {
            try baseResolver.propose(.cancel(futureID: original.id), now: now)
        }
        #expect(throws: PlanError.invalidChange) {
            try baseResolver.propose(.insert(base.version()), now: now)
        }
    }

    @Test func editsCannotEraseAnActiveReplacementOrSilentlyDiscardFutureLeave() throws {
        var draft = try ScheduleDraft(effective: day(5))
        try draft.fill(.twoTwo, with: type())
        let version = try draft.version()
        let target = try resolver([version]).resolve(in: clock.dayInterval(on: day(5)))
        let key = try #require(target.periods.first?.id)
        let today = try clock.dayInterval(on: day(2))
        let moved = PlanChange(id: key, reason: "Early", operation: .replace("Sample", 3, today))
        #expect(throws: PlanError.invalidChange) {
            try resolver([version], changes: [moved]).propose(.cancel(futureID: version.id), now: today.start)
        }
        let leave = PlanChange(id: key, reason: "Leave", operation: .absence)
        let proposal = try resolver([version], changes: [leave]).propose(.cancel(futureID: version.id), now: today.start)
        #expect(proposal.unresolved == [key])
    }

    @Test func rejectInvalidDraftAndAmbiguousMidnight() throws {
        var draft = try ScheduleDraft(effective: day(2))
        try draft.fill(.twoTwo, with: type(20,8))
        #expect(throws: PlanError.invalidPeriod) { try draft.version() }
        draft.mode = .manual
        draft.manual[try day(1)] = []
        #expect(throws: PlanError.invalidRange) { try draft.version() }
    }

    @Test func nightAtEndOfPreviewChecksTheFollowingMorning() throws {
        let start = try day(1)
        let night = try DaySlot(id: UUID(), type: type(20,8,offset: 1))
        let cycle = Array(repeating: [DaySlot](), count: 13) + [[night]]
        let otherDay = try clock.dayInterval(on: day(15))
        let other = UUID()
        let span = try #require(WorkInterval(start: otherDay.start.addingTimeInterval(7 * 3600),
                                             end: otherDay.start.addingTimeInterval(9 * 3600)))
        let row = PlanChange(id: OccurrenceKey(profile: other, origin: .extra(UUID())),
                             reason: "Example", operation: .extra("Day", 2, span))
        let job = PlanResolver(profile: other, zone: "UTC", versions: [], changes: [row])
        let now = try clock.dayInterval(on: start).start
        let version = PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: cycle))
        let result = try resolver([]).propose(.insert(version), now: now, otherProfiles: { try job.resolve(in: $0).periods })
        #expect(result.conflicts.count == 2 && result.conflicts.contains(row.id))
        #expect(!span.overlaps(result.previewRange))
    }

    @Test func cancellingFutureDaysOffChecksRestoredManualWorkOutsidePreview() throws {
        let later = try day(25)
        let slot = try DaySlot(id: UUID(), type: type(11,13))
        let old = try PlanVersion(id: UUID(), effective: day(1), pattern: .manual([later: [slot]]))
        let disabled = try ScheduleDraft(effective: day(3)).version()
        let range = try clock.dayInterval(on: later)
        let other = UUID()
        let change = PlanChange(id: OccurrenceKey(profile: other, origin: .extra(UUID())), reason: "Sample",
                                operation: .extra("Extra", 1, range))
        let overlap = try PlanResolver(profile: other, zone: "UTC", versions: [], changes: [change]).resolve(in: range)
        let now = try clock.dayInterval(on: day(2)).start
        let output = try resolver([old,disabled]).propose(.cancel(futureID: disabled.id), now: now,
                                                          otherProfiles: { _ in overlap.periods })
        #expect(output.window.periods.isEmpty)
        #expect(output.conflicts.count == 2)
        #expect(output.conflicts.contains(change.id))
    }

    @Test func movingAChangeLaterIncludesConflictsOnRestoredDays() throws {
        let first = try day(1)
        let slot = try DaySlot(id: UUID(), type: type())
        let base = PlanVersion(id: UUID(), effective: first, pattern: .cycle(anchor: first, days: [[slot]]))
        let off = try ScheduleDraft(effective: day(3)).version()
        let delayed = try ScheduleDraft(effective: day(25)).version()
        let other = UUID()
        let otherDay = try day(20)
        let otherSlot = try DaySlot(id: UUID(), type: type(10,11))
        let work = PlanVersion(id: UUID(), effective: otherDay, pattern: .manual([otherDay: [otherSlot]]))
        let overlap = try PlanResolver(profile: other, zone: "UTC", versions: [work], changes: [])
            .resolve(in: clock.dayInterval(on: otherDay))
        let now = try clock.dayInterval(on: day(2)).start
        let changed = try resolver([base,off]).propose(.revise(futureID: off.id, replacement: delayed),
                                                       now: now, otherProfiles: { _ in overlap.periods })
        #expect(changed.conflicts.count == 2)
        #expect(changed.added.count == 14)
        #expect(changed.interveningStartsAdded == 8)
        #expect(changed.interveningStartsRemoved == 0)
        #expect(changed.firstInterveningConflict != nil)
        #expect(changed.additionalWindow?.periods.isEmpty == true)
        #expect(clock.localDay(containing: changed.previewRange.start) == off.effective)
        let earlier = try clock.dayInterval(on: off.effective)
        let extra = PlanChange(id: OccurrenceKey(profile: other, origin: .extra(UUID())), reason: "Sample",
                               operation: .extra("Early", 3, earlier))
        let expected = try PlanResolver(profile: other, zone: "UTC", versions: [], changes: [extra]).resolve(in: earlier)
        let both = try resolver([base,off]).propose(.revise(futureID: off.id, replacement: delayed), now: now,
                                                    otherProfiles: { _ in expected.periods + overlap.periods })
        #expect(both.conflicts.count == 4)
    }

    @Test func backdatedSetupShowsUpcomingDays() throws {
        let now = try clock.dayInterval(on: day(31)).start
        let version = try ScheduleDraft(effective: day(1)).version()
        let proposal = try resolver([]).propose(.insert(version), now: now)
        #expect(proposal.previewRange.start == now)
        #expect(proposal.previewRange.seconds == 14 * 24 * 3600)
        #expect(proposal.affectedSince == version.effective)
    }

    @Test func missingExclusiveEndDoesNotBreakPreview() throws {
        let zone = try #require(TimeZone(identifier: "Pacific/Apia"))
        let local = WorkCalendar(timeZone: zone)
        let start = try #require(LocalDay(year: 2011, month: 12, day: 16))
        let range = try local.span(starting: start, days: 14)
        #expect(range.seconds == 14 * 24 * 3600)
        #expect(local.localDay(containing: range.end)?.day == 31)
        let withMissingDay = try local.span(starting: start, days: 15)
        #expect(range == withMissingDay)
    }

    @Test func manualBeyondPreviewStillWarnsAboutAdjacentNightAndFacts() throws {
        let start = try day(1)
        let later = try day(20)
        let next = try day(21)
        let now = try clock.dayInterval(on: start).start
        let slot = try DaySlot(id: UUID(), type: type(20,8,offset: 1))
        let other = try DaySlot(id: UUID(), type: type(7,9))
        let manual = PlanVersion(id: UUID(), effective: start, pattern: .manual([later: [slot]]))
        let neighbor = PlanVersion(id: UUID(), effective: start, pattern: .manual([next: [other]]))
        let work = PlanResolver(profile: UUID(), zone: "UTC", versions: [neighbor], changes: [])
        let report = try resolver([]).propose(.insert(manual), now: now,
                                              otherProfiles: { try work.resolve(in: $0).periods })
        #expect(report.window.periods.isEmpty && report.conflicts.count == 2)
        let facts = try resolver([]).propose(.insert(manual), now: now, factConflicts: { periods, _ in
            Set(periods.map(\.id))
        })
        #expect(facts.conflicts.count == 1)
    }
}
