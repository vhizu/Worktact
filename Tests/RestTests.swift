import Foundation
import Testing
@testable import Worktact

struct RestTests {
    private let meal = BreakKind(id: UUID(), name: "A", paid: false, countsTowardLimit: true,
                                 targetSeconds: 30 * 60)
    private let short = BreakKind(id: UUID(), name: "B", paid: true, countsTowardLimit: true)
    private let other = BreakKind(id: UUID(), name: "C", paid: false, countsTowardLimit: false)

    private func ledger(limit: Int?) throws -> BreakLedger {
        try BreakLedger(policy: BreakPolicy(kinds: [meal, short, other], defaultKind: short.id,
                                           limitSeconds: limit.map { $0 * 60 }))
    }

    private func at(_ minute: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(minute) * 60)
    }

    private func bounds(_ now: Int, end: Int? = nil) -> RestBounds {
        RestBounds(start: at(0), end: end.map(at), now: at(now))
    }

    private func span(_ a: Int, _ b: Int) throws -> WorkInterval {
        try #require(WorkInterval(start: at(a), end: at(b)))
    }

    @Test(arguments: [nil, 0, 7, 30, 120, 150] as [Int?])
    func sharedBudgetAndIndependentPayment(_ limit: Int?) throws {
        var book = try ledger(limit: limit)
        try book.add(id: UUID(), kind: meal.id, span: span(1400, 1430), in: bounds(1450))
        try book.add(id: UUID(), kind: short.id, span: span(1430, 1440), in: bounds(1450))
        try book.add(id: UUID(), kind: other.id, span: span(1440, 1447), in: bounds(1450))
        let status = try book.summary(in: bounds(1450))
        #expect(status.countedSeconds == 40 * 60)
        #expect(status.allSeconds == 47 * 60)
        #expect(status.remainingSeconds == limit.map { TimeInterval($0 - 40) * 60 })
        #expect(status.unpaid.seconds == 37 * 60)
        #expect(status.active == nil)
    }

    @Test func timerRestartOverrunAndAutomaticClosure() throws {
        let id = UUID()
        var original = try ledger(limit: 7)
        try original.start(id: id, kind: meal.id, in: bounds(1425))
        let data = try JSONEncoder().encode(original)
        var copy = try JSONDecoder().decode(BreakLedger.self, from: data)
        #expect(copy == original)
        let active = try copy.summary(in: bounds(1470))
        #expect(active.active?.id == id)
        #expect(active.allSeconds == 45 * 60)
        #expect(active.remainingSeconds == TimeInterval(-38 * 60))
        #expect(throws: RestError.alreadyActive) {
            try copy.start(id: UUID(), kind: short.id, in: bounds(1470))
        }
        let closed = try copy.summary(in: bounds(2000, end: 1480))
        #expect(closed.needsCorrection?.id == id)
        #expect(closed.active == nil)
        #expect(closed.allSeconds == 0 && closed.unpaid.seconds == 0)
        #expect(throws: RestError.shiftClosed) { try copy.finish(id, in: bounds(2000, end: 1480)) }
        try copy.correct(id, kind: meal.id, span: span(1425,1470), in: bounds(2000, end: 1480))
        let corrected = try copy.summary(in: bounds(2500, end: 1480))
        #expect(corrected.needsCorrection == nil)
        #expect(corrected.allSeconds == 45 * 60)
    }

    @Test func duplicateAndConflictDoNotChangeHistory() throws {
        var book = try ledger(limit: nil)
        let id = UUID()
        try book.start(id: id, kind: short.id, in: bounds(5))
        #expect(throws: RestError.invalidTime) { try book.finish(id, in: bounds(4)) }
        try book.finish(id, in: bounds(20))
        let good = book
        #expect(throws: RestError.notActive) { try book.finish(id, in: bounds(30)) }
        #expect(throws: RestError.overlap) {
            try book.add(id: UUID(), kind: meal.id, span: span(15,25), in: bounds(30))
        }
        #expect(throws: RestError.duplicate) {
            try book.add(id: id, kind: meal.id, span: span(20,25), in: bounds(30))
        }
        #expect(throws: RestError.outsideShift) { try book.summary(in: bounds(30, end: 19)) }
        #expect(throws: RestError.outsideShift) {
            try book.correct(id, kind: short.id, span: span(-1,10), in: bounds(30))
        }
        #expect(book == good)
        try book.remove(id, in: bounds(30))
        #expect(book.sessions.isEmpty)
    }

    @Test func invalidRulesFailBeforeStarting() throws {
        var policy = try ledger(limit: nil).policy
        policy.kinds.append(meal)
        #expect(throws: RestError.invalidRule) { try policy.validate() }
        policy.kinds = [short]
        policy.warningBeforeLimit = 1
        #expect(throws: RestError.invalidRule) { try policy.validate() }
        policy.limitSeconds = -1
        #expect(throws: RestError.invalidRule) { try policy.validate() }
    }

    @Test func rejectDuplicateIDsAndOverlapsDuringDecode() throws {
        struct Fixture: Encodable {
            let policy: BreakPolicy
            let sessions: [BreakSession]
        }
        let policy = try ledger(limit: nil).policy
        let first = BreakSession(id: UUID(), kindID: meal.id, start: at(1), end: at(8))
        let duplicate = BreakSession(id: first.id, kindID: short.id, start: at(9), end: at(10))
        let overlap = BreakSession(id: UUID(), kindID: short.id, start: at(7), end: at(10))
        let bytes = try JSONEncoder().encode(Fixture(policy: policy, sessions: [first, duplicate]))
        #expect(throws: RestError.duplicate) { try JSONDecoder().decode(BreakLedger.self, from: bytes) }
        let invalid = try JSONEncoder().encode(Fixture(policy: policy, sessions: [first, overlap]))
        #expect(throws: RestError.overlap) { try JSONDecoder().decode(BreakLedger.self, from: invalid) }
    }
}
