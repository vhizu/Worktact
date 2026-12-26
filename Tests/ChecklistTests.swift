import Foundation
import Testing
@testable import Worktact

struct ChecklistTests {
    private let now = Date(timeIntervalSince1970: 1)
    private let profile = UUID()
    private let must = UUID()
    private let extra = UUID()

    private var draft: ChecklistDraft {
        ChecklistDraft(title: "A", items: [
            .init(id: must, title: "Required", required: true),
            .init(id: extra, title: "Optional", required: false)
        ], atShiftStart: true)
    }

    private func key(_ template: ChecklistTemplate, _ source: ChecklistSource) -> ChecklistKey {
        .init(profile: profile, template: template.id, source: source)
    }

    @Test func shiftRetryKeepsTheOriginalRunAfterEditOrArchive() throws {
        var book = try ChecklistTemplate(profile: profile, schema: draft)
        let initial = book.current
        let first = key(book, .shift(UUID())), second = key(book, .shift(UUID()))
        var a = try book.start(first, at: now, basedOn: initial.id, existing: nil)
        try a.apply(.set(must, checked: true), to: first, revision: 0, at: now)
        try a.apply(.complete, to: first, revision: 1, at: now)
        var next = draft
        next.items.swapAt(0, 1)
        next.items[1].title = "Renamed"
        try book.publish(next, basedOn: initial.id)
        #expect(book.current.sequence == 2)
        #expect(a.version == initial)
        #expect(a.completed && a.progress.done == 1 && a.progress.total == 2)
        #expect(try book.start(first, at: now, basedOn: book.current.id, existing: a) == a)
        let b = try book.start(second, at: now, basedOn: book.current.id, existing: nil)
        #expect(!b.completed && b.checked.isEmpty && b.remainingRequired.first?.title == "Renamed")
        #expect(throws: ChecklistIssue.wrongTarget) {
            try book.start(second, at: now, basedOn: initial.id, existing: a)
        }
        book.setArchived(true)
        #expect(try book.start(first, at: now, basedOn: initial.id, existing: a) == a)
        #expect(throws: ChecklistIssue.archived) {
            try book.start(key(book, .manual(UUID())), at: now, basedOn: book.current.id, existing: nil)
        }
        let encoded = try JSONEncoder().encode(a)
        #expect(try ArchiveJSON.decode(ChecklistRun.self, from: encoded) == a)
        let archive = try JSONEncoder().encode(book)
        #expect(try ArchiveJSON.decode(ChecklistTemplate.self, from: archive) == book)
    }

    @Test func changesAreScopedAndCompletionIsExplicit() throws {
        let book = try ChecklistTemplate(profile: profile, schema: draft)
        let manual = key(book, .manual(UUID()))
        var run = try book.start(manual, at: now, basedOn: book.current.id, existing: nil)
        let elsewhere = ChecklistKey(profile: UUID(), template: book.id, source: manual.source)
        #expect(throws: ChecklistIssue.wrongTarget) {
            try run.apply(.set(must, checked: true), to: elsewhere, revision: 0, at: now)
        }
        #expect(throws: ChecklistIssue.unknownItem) {
            try run.apply(.set(UUID(), checked: false), to: manual, revision: 0, at: now)
        }
        try run.apply(.set(extra, checked: true), to: manual, revision: 0, at: now)
        #expect(try !run.apply(.set(extra, checked: true), to: manual, revision: 1, at: now))
        #expect(throws: ChecklistIssue.stale) {
            try run.apply(.set(must, checked: true), to: manual, revision: 0, at: now)
        }
        #expect(throws: ChecklistIssue.missingRequired) {
            try run.apply(.complete, to: manual, revision: 1, at: now)
        }
        #expect(run.revision == 1 && run.checked == [extra])
        try run.apply(.set(must, checked: true), to: manual, revision: 1, at: now)
        #expect(!run.completed && run.remainingRequired.isEmpty)
        try run.apply(.complete, to: manual, revision: 2, at: now)
        #expect(throws: ChecklistIssue.alreadyClosed) {
            try run.apply(.set(must, checked: false), to: manual, revision: 3, at: now)
        }
        try run.apply(.reopen, to: manual, revision: 3, at: now)
        try run.apply(.set(must, checked: false), to: manual, revision: 4, at: now)
        #expect(!run.completed && run.remainingRequired.map(\.id) == [must])
    }

    @Test func invalidDraftsNeverReplaceTheLiveVersion() throws {
        var book = try ChecklistTemplate(profile: profile, schema: draft)
        let prior = book
        var change = draft
        change.items.append(change.items[0])
        #expect(throws: ChecklistIssue.duplicate) { try book.publish(change, basedOn: prior.current.id) }
        change.items = []
        #expect(throws: ChecklistIssue.malformed) { try book.publish(change, basedOn: prior.current.id) }
        change = draft
        change.title = "\u{2800}"
        #expect(throws: ChecklistIssue.malformed) { try book.publish(change, basedOn: prior.current.id) }
        #expect(throws: ChecklistIssue.stale) { try book.publish(draft, basedOn: UUID()) }
        #expect(book == prior)
    }

    @Test func corruptedProgressIsRejectedBeforeImport() throws {
        let book = try ChecklistTemplate(profile: profile, schema: draft)
        let id = key(book, .shift(UUID()))
        var run = try book.start(id, at: now, basedOn: book.current.id, existing: nil)
        try run.apply(.set(extra, checked: true), to: id, revision: 0, at: now)
        let valid = try JSONEncoder().encode(run)
        let dict = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        for patch: [String: Any] in [["checked": [extra.uuidString, extra.uuidString]],
                                     ["checked": [UUID().uuidString]], ["revision": -1], ["revision": 2],
                                     ["completed": true, "revision": 2]] {
            let data = try JSONSerialization.data(withJSONObject: dict.merging(patch) { _, b in b })
            #expect(throws: ChecklistIssue.self) { try JSONDecoder().decode(ChecklistRun.self, from: data) }
        }
    }

    @Test func calendarUsesCivilRhythmAndShowsGapsWithoutCreatingAnInstance() throws {
        let first = try #require(LocalDay(year: 2024, month: 3, day: 8))
        let day = try #require(first.adding(days: 2))
        let night = try #require(WallTime(hour: 2, minute: 30))
        let noon = try #require(WallTime(hour: 12))
        var plan = ChecklistSchedule(zone: "America/New_York", first: first, rhythm: .every(days: 2),
                                     slots: [.init(id: UUID(), time: noon), .init(id: UUID(), time: night)])
        let next = try #require(first.adding(days: 1))
        #expect(try plan.due(on: next).isEmpty)
        let due = try plan.due(on: day)
        try #require(due.count == 2)
        #expect(due[0].resolution == nil)
        let at = try #require(due[1].resolution?.date)
        var schema = draft
        schema.schedule = plan
        let book = try ChecklistTemplate(profile: profile, schema: schema)
        #expect(throws: ChecklistIssue.inactive) {
            try book.start(key(book, due[0].source), at: at, basedOn: book.current.id, existing: nil)
        }
        #expect(throws: ChecklistIssue.tooEarly) {
            try book.start(key(book, due[1].source), at: at.addingTimeInterval(-1), basedOn: book.current.id, existing: nil)
        }
        let run = try book.start(key(book, due[1].source), at: at, basedOn: book.current.id, existing: nil)
        #expect(run.source == due[1].source)
        plan.rhythm = .weekdays([1, 7])
        #expect(try plan.due(on: day).count == 2)
        plan.rhythm = .weekdays([7, 7])
        #expect(throws: ChecklistIssue.invalidSchedule) { try plan.validate() }
        plan.rhythm = .every(days: 0)
        #expect(throws: ChecklistIssue.invalidSchedule) { try plan.validate() }
    }

    @Test func foldProducesOneKeyEvenWhenClockOrVersionChanges() throws {
        let day = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let wall = try #require(WallTime(hour: 1, minute: 30))
        var plan = ChecklistSchedule(zone: "America/New_York", first: day, rhythm: .weekdays([7]),
                                     slots: [.init(id: UUID(), time: wall)])
        let occurrences = try plan.due(on: day)
        try #require(occurrences.count == 1)
        let fold = try #require(occurrences.first?.resolution)
        #expect(fold.secondOccurrence == fold.date.addingTimeInterval(3600))
        plan.slots[0].time = try #require(WallTime(hour: 3))
        #expect(try plan.due(on: day).first?.source == occurrences.first?.source)
    }
}
