import Foundation
import Testing
@testable import Worktact

struct TrackingPolicyTests {
    @Test func optOutClearsCursorAndBackdatedConsentDoesNotMutate() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        var policy = TrackingPolicy(profile: UUID(), zone: "UTC")
        try policy.validate()
        #expect(policy.consent == nil && policy.checkedThrough == nil)
        try policy.setConsent(firstStart: start, now: start)
        policy.checkedThrough = start.addingTimeInterval(100)
        let before = policy
        #expect(throws: TrackingError.invalidWindow) { try policy.setConsent(firstStart: start, now: start.addingTimeInterval(50)) }
        #expect(policy == before)
        try policy.setConsent(firstStart: nil, now: start.addingTimeInterval(110))
        #expect(policy.checkedThrough == nil && policy.consent == nil)
        policy.checkedThrough = start
        #expect(throws: TrackingError.invalidWindow) { try policy.validate() }
    }

    @Test func importedExceptionsCannotEscapeTheCivilCalendar() throws {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let key = OccurrenceKey(profile: UUID(), origin: .extra(UUID()))
        for length in [4e11, 1e30, 1e100] {
            let span = try #require(WorkInterval(start: now, end: now.addingTimeInterval(length)))
            let change = PlanChange(id: key, reason: "A", operation: .extra("B", 0, span))
            let row = ExceptionRecord(change: change, modified: now, revision: 1, retired: false)
            #expect(throws: PlanError.invalidChange) { try row.validate() }
        }
    }

    @Test func archiveAndAuditRejectMalformedReferences() throws {
        let profile = UUID()
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let change = PlanChange(id: OccurrenceKey(profile: profile, origin: .extra(UUID())),
                                reason: "Example", operation: .absence)
        let record = ExceptionRecord(change: change, modified: now, revision: 1, retired: false)
        #expect(throws: PlanError.invalidChange) { try record.validate() }
        let invalid = TrackingEvent(id: UUID(), profile: profile, category: .actual, target: "Sample text",
                                    reason: .manual, changed: now, revision: 1)
        #expect(throws: TrackingError.invalid) { try invalid.validate() }
        let event = TrackingEvent(id: UUID(), profile: profile, category: .exception, target: change.id.storageKey,
                                  reason: .clear, changed: now, revision: 1)
        try event.validate()
    }

    @Test func futureEditDoesNotRewriteBreakOrTypeSnapshot() throws {
        let start = try #require(WallTime(hour: 8))
        let end = try #require(WallTime(hour: 16))
        let period = WallPeriod(id: UUID(), start: start, end: end, endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "A", colorRGB: 0, periods: [period])
        let record = ShiftTypeRecord(profile: UUID(), snapshot: type, created: .distantPast, current: true)
        try record.validate()
        let invalid = ShiftTypeSnapshot(typeID: type.typeID, versionID: UUID(), name: "B",
                                        colorRGB: 0, periods: [period,period])
        #expect(throws: PlanError.invalidType) { try invalid.validate() }
        let kind = BreakKind(id: UUID(), name: "Synthetic", paid: true, countsTowardLimit: true)
        var policy = TrackingPolicy(profile: record.profile, zone: "UTC")
        policy.breaks = BreakPolicy(kinds: [kind], defaultKind: kind.id)
        let now = Date(timeIntervalSinceReferenceDate: 20)
        let shift = try ActualShift(id: UUID(), profile: record.profile, zone: "UTC", planned: nil, source: .manual,
                                    phase: .working(start: now, deadline: nil), policy: policy.breaks, now: now)
        policy.breaks.kinds[0].paid = false
        #expect(shift.rest.policy.kinds[0].paid)
        #expect(record.snapshot == type)
    }
}
